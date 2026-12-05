# 04: a resume waits for a restored agent

Status: not started.

- **Depends on:** none. **Parallel with:** 01, 02, 03 (wave 0).
- **Size:** S, est ~70 LOC (bottom-up ~45 × 1.5). **Axis:** business rule (when an adopted tab counts as alive).
- **Files:** `lib/wf/adapter.rb`, `lib/wf/adapters/herdr.rb`, `lib/wf/adapters/fake.rb`, `lib/wf/runner.rb` (`adopt_session` only, `:442`–`:459`).

**Job:** When the owner (or, later, the daemon) resumes a run right after a reboot, while herdr is still bringing the agent back into its tab, the run adopts the restored agent instead of opening a second tab, observed via `session.opened{adopted: true}` with the recorded tab id in the resumed run's log.

## Goal

Overview D7. The spike (SPIKES.md, "Reboot simulation") found herdr answers with its saved `idle` status about a second before the agent process exists, and an adopted pane that shows only its shell is "not alive" (`lib/wf/adapters/herdr.rb:198`–`:202`). So today a resume in that window opens a second agent next to the one herdr is restoring. This slice applies the spike's rule, in the adapter, for every resume.

## Behavior

- `Adapter#await_agent(handle, command:, grace:)` → `:back` | `:lost`; the base class answers `alive?(handle) ? :back : :lost`.
- `Adapters::Herdr#await_agent`: `tab_exists?` false → `:lost` at once. Otherwise poll `pane process-info --pane <id>` every 0.5 s: `:back` once a `foreground_processes[].name` equals the agent's name (`Herdr.agent_name(command)`: the basename of the first word of `command` that isn't `env`, `exec` or `NAME=value`; nil when there is none or when the command is more than one shell command (`;`, `&&`, `||`, `|`), and then any foreground process other than the shell counts); `:lost` on `pane_not_found` or when `grace` runs out. `agent_status` is not read. The sleep and the clock are injectable (`sleep:` keyword, default `Kernel#sleep`, and a monotonic now).
- `Adapter::RESTORE_GRACE = 15` (on the base class, so the runner names no adapter).
- `Adapters::Herdr#server_up?`: `herdr status --json` → `server.running == true`; false on a failed call; `Adapter::Error` when herdr isn't on PATH (08 tells "unknown" from "waiting" with it).
- `Adapters::Fake#await_agent`: `:back` when the tab exists and is alive; a scripted `restoring: <n polls>` on a tab makes it `:lost` for a shorter grace, `:back` otherwise (enough for the runner test below).
- `Runner#adopt_session`: after finding the role's last `session.opened`, `adapter.adopt(handle)` then `adapter.await_agent(handle, command: p["command"], grace: Adapter::RESTORE_GRACE)`; adopted on `:back`, a new tab (as today) on `:lost`. The adapter's `adopt` stays, so `alive?` keeps no start-up grace for the pane afterwards.

## Tests

- `test/herdr_adapter_test.rb`: a pane whose foreground is the shell for three polls, then `claude`, is `:back` for `claude --model sonnet`; one that stays at the shell past the grace is `:lost`; a pane whose foreground is `bash` running something else is not `:back` for `pi`; a missing tab is `:lost` without polling; `pane_not_found` is `:lost`; `agent_name` for `claude --model x`, `env FOO=1 pi --session s`, `/usr/local/bin/claude`, `export X=1; claude` (more than one command: nil, so the shell rule applies); `server_up?` true, false, and herdr missing.
- `test/resume_test.rb`: a run stopped mid-turn whose fake tab is `restoring` for a few polls resumes with `session.opened{adopted: true}` and the same tab id, and no second launch.
- AT-11 passes unchanged.

## Done when

A resume whose recorded herdr pane shows only its shell for a few seconds and then the launched agent adopts that tab (`adopted: true`, same tab id, one launch in all), a pane that never gets its agent back is replaced after the grace, and `rake test` passes.

## Deployment

Not applicable: changes only how `wf resume` decides adoption; a resume with a lost tab can now take up to 15 s longer, which the resume line says (`waiting for <role>'s agent in tab <label> (up to 15s)`).
