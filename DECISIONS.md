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
