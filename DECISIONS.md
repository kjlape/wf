# DECISIONS

These are the choices I made where the brief was silent, one line each.

- Ruby found: 4.0.6 (linuxbrew). The gemspec requires >= 3.2. No gems added. Minitest and rake come from the system.
- Run ids are `r-` plus 4 hex digits. If a generated id is already in use, a new one is drawn (up to 10 tries).
- `.wf/.gitignore` (`*`) is written when the run lock is first taken, so run state never shows up in `git status`.
- The workflow source is stored as a blob whose address is the `workflow.bound` digest. The write path and `wf status` load the bound definition from that blob and never re-read `./workflow.rb`.
- Loading a bound definition re-checks trust. The runner and the agent's `wf done` must therefore see the same user-level trust dir (same `XDG_STATE_HOME`).
- `Projection.fold(events, definition)` takes the definition, because step→role and exits live there (see LEAKS.md).
- Exit 65 is checked against `WF_STEP`'s declared exits. It falls back to the current step's exits when `WF_STEP` is not a step. An absent `exit=` is a 66, not a 65.
- `wf post` parses leading `key=value` words as fields and treats the rest as the text. Text comes from stdin only when stdin is not a TTY. Empty text is a 66.
- "Run not live" (67) means no process holds the `.wf/lock` flock. This is checked by a non-blocking shared flock, which also works from inside the runner process.
- A torn final line in `events.jsonl` is truncated under the append lock before the next append. It was never a committed event.
- Every string field in an event payload must be 4 KB or less. A larger field is refused by `Store#append` with a hint to store it as a `<name>_ref` blob.
- The poll order is: sleep, then status (recording edges), then check the log for an accepted report, then `alive?`, then the idle-edge and timeout checks. The ready wait observes before it sleeps.
- `unknown` status is never recorded as `agent.signaled`. Only `idle`, `busy` and `exit` are signals.
- When the adapter has the `:status` capability, a status that stays `unknown` for 10 s at startup (with the process alive) counts as ready. This makes unrecognized harnesses usable. Without `:status`, the ready wait is skipped.
- When the process is gone mid-turn, the runner appends `agent.signaled exit` and `turn.ended{outcome: error, message: "harness exited"}` before `run.ended{blocked, harness_exited}`.
- A runner exception ends the run with `run.ended{cause: error, reason: <class: message, 300 chars>, rc: 2}`. Ctrl-C ends it with `{cause: error, reason: interrupted, rc: 130}`.
- Callable `launch:`/`cwd:` take zero args or one context (`run`, `role`, `step`, `invocation_dir`). A relative `cwd` is expanded against the invocation dir.
- A later step whose role already has a session reuses that session; there is still one tab per role per run. See LEAKS.md for the stale `WF_STEP` this causes.
- Durations: `2.hours` and `90.minutes` are available by defining `Numeric#second(s)/minute(s)/hour(s)` only when absent. Durations are plain seconds.
- Step names `done` and `blocked` are reserved because they are transition targets.
- `prompt_via: :arg` raises "not implemented" at definition time. `mux :tmux` raises at bind, and `:tmux` accepts only `session:`.
- Each AT's request and workflow name live under a `run:` key in its `script.yml`.
- AT normalization renders the test directory as `TESTDIR` and an expected `digest: ANY` as "any sha256". The harness also fails if script actions are left unplayed.
- `rake test` runs unit tests and ATs. `rake at` runs only the ATs. `rake smoke` runs the herdr smoke test, which is kept out of `rake test` so a plain test run never opens tabs in the owner's herdr.
- Herdr: everything except PATH goes to the pane through `tab create --env`. Shell rc files rebuild PATH, so the adapter types `export PATH='<wf exe>:<runner PATH>'; <command>` with `pane run`.
- Herdr: `send_text` uses `agent prompt` and falls back to `pane send-text` + `send-keys Enter` on `agent_not_ready`, which herdr returns for self-reported agents.
- Herdr status map: `working`/`blocked` → busy, `idle`/`done` → idle, no agent → unknown. `blocked` (an approval dialog) counts as busy because the turn is still in progress and the owner is watching.
- Herdr: after a prompt, if herdr's `state_change_seq` has moved but the adapter only ever saw idle, `status` returns `:busy` once. Without this, a turn that started and finished between two polls would leave the runner waiting forever.
- Herdr `alive?` is true while the pane's foreground process group is not the shell. Before the command is first seen running, it also counts as alive (startup).
- Herdr workspace: inside a pane (`HERDR_ENV=1`) the adapter uses `HERDR_WORKSPACE_ID`. Outside, it uses the workspace whose `worktree.repo_root` equals the invocation dir's git toplevel; otherwise it refuses with a hint.
- Herdr bind refuses `compatible: false` or `endpoint_compatible: false`, and warns on `server_binary_stale: true` (observed: client 0.9.5, server 0.9.1).

## Iteration 2 (a git worktree per run)

- The worktree is opt-in with one top-level line, `worktree` (optionally `worktree base: "<ref>"`, default `HEAD`). This was the owner's choice: hello-world and AT-1 to AT-3 are unchanged.
- The branch is `wf/<run>`. The path is `<state dir>/worktrees/<run>`, so it is covered by `.wf/.gitignore`; the main checkout's `git status` stays clean.
- The base ref is resolved to a commit at bind, before any event, so a bad base or a non-repository refuses the run without creating one. The resolved sha is recorded in `worktree.created{path, branch, base, head}`.
- A worktree starts from a commit: uncommitted changes in the main checkout are not carried into it.
- Worktrees and their branches are left in place when a run ends, like tabs. Merging and cleanup belong to delivery (iteration 8).
- The default agent cwd is the worktree plus the repo-relative directory `wf run` was invoked from. When that directory is untracked or ignored (so it is absent from the worktree), the agent starts at the worktree root and the runner warns. A relative `cwd:` resolves inside the worktree. Callables get `ctx.worktree`.
- `WF_WORKTREE` is now the worktree root (the invocation dir without a worktree), not the agent's cwd. The brief said "equal to cwd for now".
- `Wf::Git` is the only code that runs git (`toplevel`, `resolve`, `add_worktree`), using plain `git worktree add`. herdr is not used to create worktrees, so ATs exercise real git with the fake adapter.
- `:group` adapter capability: `group(path:, repo:, label:)` returns an opaque id, and `launch` takes `group:`. The runner opens one group per run right after `worktree.created` and records `group.opened{group_id, path, label}`. Adapters without `:group` (the fake) skip it.
- herdr `group` = `herdr worktree open --cwd <repo> --path <worktree> --label <run> --no-focus`. The workspace's initial shell tab is closed after the first role's tab opens. A failure to close it is ignored (cosmetic).
- AT harness: every AT runs in a fresh git repo (one deterministic commit holding `workflow.rb`). The temp dir is scrubbed to `TESTDIR` wherever it appears in a string, not only on exact match. An expected `ANY` matches any non-null value, generalizing the old `digest: ANY`. After every AT, each `worktree.created` is checked on disk against `git worktree list`, and every launch's cwd must lie inside it.
- An agent is never launched in a directory that does not exist. The runner checks the resolved cwd before `launch`; a missing one ends the run `error` without opening a tab.
- The herdr adapter compares the `tab create` response's `root_pane.cwd` with the requested cwd. On a mismatch it closes the tab and refuses before typing the launch command.
