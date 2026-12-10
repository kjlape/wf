# 07: a resumed tmux run finds its agent

Status: done (2026-12-10). Choices made while building are in DECISIONS, "Cycle multiplexers 07": notably a resumed run without a worktree keeps its recorded group (one line in `rebuild_workspace`), and a recorded session counts as the run's only while it still has the run's name.

- **Depends on:** 06.
  - **Parallel with:** 03 (wave 2).
- **Size:** S, est ~80 LOC (bottom-up ~55 × 1.5; analogue: daemon 04, herdr's `await_agent`, ~70).
  - **Axis:** workflow step (resume).
- **Files:** `lib/wf/adapters/tmux.rb`, `test/tmux_adapter_test.rb`, `test/tmux_smoke_test.rb`.

**Job:** When a tmux run's runner dies and the owner (or the daemon) resumes it, the run takes over the agent's window if it is still there and still tagged for this run. Otherwise the run reopens the agent with the log so far: when tmux's server died, the machine rebooted, or the id now names another window. Observed via `session.opened{adopted: true}` and no second window in the first case, and a fresh session and window in the others.

## Goal

Pitch section 2 for tmux; overview D10 (no `:restore`) and D25.

## Behavior

- `adopt(handle)`: from now on, a pane whose foreground is the shell counts as not alive (herdr's rule, `lib/wf/adapters/herdr.rb:168`).
- `await_agent(handle, command:, grace:)`:
  - `:lost` at once when `window_exists?(handle)` is false. That covers a missing window, a server that is down (`no server running on …` or `error connecting to …`, both exit 1), and a tag that doesn't match the run, since ids restart after a server restart (spike).
  - Otherwise, poll as `alive?` does: `:back` when the agent holds the foreground (by name, or a non-shell group seen on two polls in a row), and `:lost` after `grace`.
  - tmux restores nothing, so no wait is worth more than the grace (spike).
- A recorded group (session) that no longer exists (`has-session -t <id>` exits 1): the adapter's `launch` opens a new session with the same name (D16). It maps the old group id to the new one for the rest of the process, so later launches in this resume land there too. The new window's `session.opened` is what clean and `g` use, so no new `group.opened` is needed, and `runner.rb` stays untouched. Record this in DECISIONS.

## Tests

- `test/tmux_adapter_test.rb`:
  - `await_agent` is `:back` for a running agent;
  - `:lost` for a missing window, a dead server, and a tag mismatch;
  - `:lost` after grace with the shell in the foreground;
  - `alive?` after `adopt`.
- `test/tmux_smoke_test.rb`:
  - kill the runner mid-turn and resume with a new runner: the window is adopted and the run reaches `done`;
  - kill the isolated server mid-turn and resume: a new session and window are opened and the run reaches `done`.
- `rake test` passes.

## Done when

Both smoke cases pass under `rake smoke:tmux`, and `rake test` passes.

## Deployment

It affects only tmux runs. Rollback: revert; resumes fall back to the base `await_agent`.
