# SPIKES (herdr 0.9.5 client, 0.9.1 server, protocol 22)

## 1. Nested sessions

Herdr has two nesting mechanisms:

- **Named sessions** (`herdr --session <name>`): separate persistent servers. Commands target one with `--session`. These are isolated, not nested. They do not appear under a workspace in the side panel. They suit experiments, not layout.
- **Worktree-linked workspaces** (`herdr worktree create --workspace <src> --branch <b> --path <p> --label <l> --no-focus`): this creates a git worktree and opens it as its own workspace, linked to the source workspace. `herdr worktree list` reports `source_workspace_id` and each worktree's `open_workspace_id`. `workspace close --group` closes "the primary workspace and its linked worktree workspaces". This grouping is almost certainly what the owner saw: agents arranged under the repo's workspace in the side panel. I did not verify the side-panel rendering visually, and did not create a worktree (iteration 2 scope).

**Fit:** this lines up with roadmap iteration 2 (a git worktree per run). For each run, the adapter would `worktree create` a linked workspace, then open one tab per role inside it. That gives the optional `group` capability for free, and `cwd`/`WF_WORKTREE` come from the returned path. Recommended as iteration 2's shape. Without it, tabs in the caller's workspace (what iteration 1 does) are fine.

**Harness extensions:** herdr's own integrations (`herdr integration status`) are hooks and extensions installed into each harness, such as `~/.claude/hooks/herdr-agent-state.sh` and `~/.pi/agent/extensions/herdr-agent-state.ts`. They call `herdr pane report-agent --source … --agent … --state idle|working|blocked`. The smoke-test stub does the same, so a wf-specific agent can self-report status.

**⚠ Owner action:** `herdr integration status` reports `claude: outdated (v10 < v11)`, and also codex and grok. Claude's status reliability rests on that hook, so run `herdr integration install claude`.

## 2. Workspace discovery

- **Inside a herdr pane:** herdr injects `HERDR_ENV=1`, `HERDR_WORKSPACE_ID`, `HERDR_TAB_ID`, `HERDR_PANE_ID` and `HERDR_SOCKET_PATH`. The adapter uses `HERDR_WORKSPACE_ID`, so tabs open in the workspace the owner is looking at.
- **Outside herdr:** the CLI still reaches the default server socket. `herdr workspace list` returns workspaces, some with `worktree.repo_root`. The adapter matches that against `git rev-parse --show-toplevel` of the invocation dir, which is the same approach as persona-run's `herdr_workspace_for`, but with a JSON parser. With no match, it refuses with a hint. An alternative would be to create a workspace (`workspace create --cwd`), but I did not do that, because it changes the owner's layout uninvited.
- A linked worktree's own workspace has `is_linked_worktree: true` and its own `checkout_path`. Iteration 2 should match on `checkout_path`, not `repo_root`, once runs live in worktrees.

## Surprises in herdr's CLI

- **`agent prompt` and self-reported agents:** `agent prompt <pane>` refuses agents that only self-report through `report-agent`, with `agent_not_ready` ("is not an active named agent"). Naming them with `agent rename` does not help. The adapter falls back to `pane send-text` + `send-keys Enter`. I did not get to check whether `agent prompt` accepts a Claude Code pane started with `pane run` (not `agent start`), because the live run was not executed (see the report). The fallback covers it either way.
- **`done` vs `idle`:** after a turn, status is `done` (completion not yet seen), not `idle`. Both mean ready.
- **Stale status after exit:** a self-reported agent's status stays `done` after its process exits, so status cannot be used for liveness. `pane process-info` (foreground pgid vs `shell_pid`) is the reliable liveness check, which matches persona-run's `herdr_pane_idle`.
- **Empty output:** `pane run` prints nothing on success. Not every command returns JSON.
- **PATH:** `tab create --env PATH=…` is overwritten by shell rc files. Other variables survive.
- **Error format:** errors are JSON on stderr with exit 1 (`{"error":{"code":"pane_not_found",…}}`). Codes seen: `pane_not_found`, `agent_not_found`, `agent_not_ready`.
- **Ids:** `w42:t2`, `w42:p2`. Tab labels are free-form and duplicates are allowed, so the adapter never reads them back.
- **Version check:** `herdr status --json` exposes `server.compatible`, `endpoint_compatible` and `server_binary_stale`. The installed server is stale (0.9.1 vs client 0.9.5) but compatible, so wf warns and continues.
