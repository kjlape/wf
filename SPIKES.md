# SPIKES (herdr 0.9.5 client, 0.9.1 server, protocol 22)

## 1. Nested sessions

Herdr has two nesting mechanisms:

- **Named sessions** (`herdr --session <name>`): separate persistent servers. Commands target one with `--session`. These are isolated, not nested. They do not appear under a workspace in the side panel. They suit experiments, not layout.
- **Worktree-linked workspaces** (`herdr worktree create --workspace <src> --branch <b> --path <p> --label <l> --no-focus`): this creates a git worktree and opens it as its own workspace, linked to the source workspace. `herdr worktree list` reports `source_workspace_id` and each worktree's `open_workspace_id`. `workspace close --group` closes "the primary workspace and its linked worktree workspaces". This grouping is almost certainly what the owner saw: agents arranged under the repo's workspace in the side panel. I did not verify the side-panel rendering visually, and did not create a worktree (iteration 2 scope).

**Iteration 2 result:** implemented as the `:group` capability. `herdr worktree open --workspace <w42>` with a temp repo's worktree fails (`worktree_not_found`): `--workspace` scopes the lookup to *that* workspace's repo. `--cwd <repo root>` works for any repo. When the repo already has a workspace (the wf repo, `w42`), the new workspace is listed under it: `herdr worktree list` shows `source_workspace_id: w42` and the worktree's own `open_workspace_id`. No `--trust-repository` was needed. `worktree open` returns the new workspace with one plain shell tab (`result.tab`, `result.root_pane`), and `already_open` says whether it existed already. wf opens its role tab with `tab create --workspace <new>` (so `--env` still works) and then closes that shell tab. The side-panel rendering was still not checked by eye.

**Original fit note:** this lines up with roadmap iteration 2 (a git worktree per run). For each run, the adapter would `worktree create` a linked workspace, then open one tab per role inside it. That gives the optional `group` capability for free, and `cwd`/`WF_WORKTREE` come from the returned path. Recommended as iteration 2's shape. Without it, tabs in the caller's workspace (what iteration 1 does) are fine.

**Harness extensions:** herdr's own integrations (`herdr integration status`) are hooks and extensions installed into each harness, such as `~/.claude/hooks/herdr-agent-state.sh` and `~/.pi/agent/extensions/herdr-agent-state.ts`. They call `herdr pane report-agent --source … --agent … --state idle|working|blocked`. The smoke-test stub does the same, so a wf-specific agent can self-report status.

**⚠ Owner action:** `herdr integration status` reports `claude: outdated (v10 < v11)`, and also codex and grok. Claude's status reliability rests on that hook, so run `herdr integration install claude`.

## 2. Workspace discovery

- **Inside a herdr pane:** herdr injects `HERDR_ENV=1`, `HERDR_WORKSPACE_ID`, `HERDR_TAB_ID`, `HERDR_PANE_ID` and `HERDR_SOCKET_PATH`. The adapter uses `HERDR_WORKSPACE_ID`, so tabs open in the workspace the owner is looking at.
- **Outside herdr:** the CLI still reaches the default server socket. `herdr workspace list` returns workspaces, some with `worktree.repo_root`. The adapter matches that against `git rev-parse --show-toplevel` of the invocation dir, which is the same approach as persona-run's `herdr_workspace_for`, but with a JSON parser. With no match, it refuses with a hint. An alternative would be to create a workspace (`workspace create --cwd`), but I did not do that, because it changes the owner's layout uninvited.
- A linked worktree's own workspace has `is_linked_worktree: true` and its own `checkout_path`. Iteration 2 should match on `checkout_path`, not `repo_root`, once runs live in worktrees.

## Surprises in herdr's CLI

- **`agent prompt` and self-reported agents:** `agent prompt <pane>` refuses agents that only self-report through `report-agent`, with `agent_not_ready` ("is not an active named agent"). Naming them with `agent rename` does not help. The adapter falls back to `pane send-text` + `send-keys Enter`. For a Claude Code pane started with `pane run`, see "Live run" below.
- **`done` vs `idle`:** after a turn, status is `done` (completion not yet seen), not `idle`. Both mean ready.
- **Stale status after exit:** a self-reported agent's status stays `done` after its process exits, so status cannot be used for liveness. `pane process-info` (foreground pgid vs `shell_pid`) is the reliable liveness check, which matches persona-run's `herdr_pane_idle`.
- **A missing `--cwd` is not an error:** `herdr tab create --cwd /nonexistent` succeeds and opens the tab in `$HOME`; the response's `root_pane.cwd` says `/home/kjlape`. This surfaced in the owner's first worktree run (r-8d84). It was invoked from the ignored `tmp/demo`, so the mapped `<worktree>/tmp/demo` did not exist. Claude started in `$HOME` and stopped at its folder-trust dialog for `/home/kjlape` (herdr status `blocked`), and the run ended `no_ready`. wf now refuses both ways: the runner checks the cwd exists, and the adapter checks the reported cwd.
- **Empty output:** `pane run` prints nothing on success. Not every command returns JSON.
- **PATH:** `tab create --env PATH=…` is overwritten by shell rc files. Other variables survive.
- **Error format:** errors are JSON on stderr with exit 1 (`{"error":{"code":"pane_not_found",…}}`). Codes seen: `pane_not_found`, `agent_not_found`, `agent_not_ready`.
- **Ids:** `w42:t2`, `w42:p2`. Tab labels are free-form and duplicates are allowed, so the adapter never reads them back.
- **Version check:** `herdr status --json` exposes `server.compatible`, `endpoint_compatible` and `server_binary_stale`. The installed server is stale (0.9.1 vs client 0.9.5) but compatible, so wf warns and continues.

## Live run (r-e2d2, Claude Code v2.1.325, 2026-11-16)

The owner ran the hello-world workflow in `tmp/demo` with the request "create hello.txt containing hi". It ended `done` after one turn, with no retries and no warnings. These are the timings from the event log:

| Moment | Time after launch |
|---|---|
| `session.opened` | 0 s |
| First `idle` (ready) | 4 s |
| `turn.started` | 4 s |
| `busy` edge | 5 s |
| `step.reported` (agent) | 10 s |
| `idle` edge, `turn.ended reported`, `run.ended done` | 12 s |

What the run showed:

- **Status signals worked.** herdr recognized the `pane run`-launched Claude as an agent (`agent: claude`), even with its hook integration reported as outdated. Every lifecycle edge arrived through status, so neither the 10 s `unknown` grace nor the missed-busy latch was needed.
- **Prompt delivery: one message, so very likely `agent prompt`.** Claude's scrollback shows the whole rendered prompt as a single multi-line user message. If the text had been typed literally (the fallback), each newline would have been an Enter, and the first line would have been submitted on its own. So `agent prompt` almost certainly accepted this pane, even though it has no agent `name`. That is unlike the self-reported stub, which herdr refused as "not an active named agent". This is inferred, not proven: the adapter does not record which path it used. Making it provable would take a one-line `message` or a field on `turn.started`, which is an event-shape change, so I left it for the owner to decide.
- **Prompt rendering:** Claude renders the `## ` headings as markdown, so they show without the `#`s. The content arrived intact.
- **No permission stop.** The owner's Claude ran in auto mode, so `wf done` did not need approval. A default-mode Claude would show a permission dialog. herdr reports that as `blocked`, which wf treats as busy, so the run waits for the owner rather than failing.
- **Settle worked as designed.** The agent posted 2 s before going idle. The runner waited for the idle edge before `turn.ended`, as §9.2 specifies.
- **The tab was left open** (`w42:t7`) and is idle at the Claude prompt.

## Live two-role run (r-446a, 2026-11-17)

The owner ran iteration 4's two-role workflow (`dev` builds, `reviewer` reviews) in `tmp/demo` with a worktree. It ended `done` in 44 s, with one turn per role and no retries.

- **Two tabs in one linked workspace:** `w4P:t2` (dev) and `w4P:t3` (reviewer). Each `step.reported` was authored by its own role.
- **Timings:** each launch took about 4 s to the first idle. dev went prompt → report in 10 s and reached idle 9 s later. The reviewer went prompt → report in 13 s and reached idle 4 s later.
- **Decision A(a) worked as intended.** The reviewer's result says it "reviewed the change to hello.txt against base 2aa3497" (the `WF_BASE` commit), and repeats build's note that the change was left uncommitted, "as the build step said". It had both the base and build's summary without being told to look for them.
- **Worth watching:** the dev left its change uncommitted, and the reviewer still saw it, because both roles share the worktree. Delivery (iteration 8) will need to decide whether a step's work is committed before the next role starts.
