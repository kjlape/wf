# 04: a resume waits for a restored agent

Status: done. `Adapter#await_agent` and `RESTORE_GRACE`; `Adapters::Herdr#await_agent`, `.agent_name`, `#server_up?`; `Adapters::Fake#restoring` and `#await_agent`; `Runner#adopt_session` waits with it. Tests in `test/herdr_adapter_test.rb` and `test/resume_test.rb`; AT-11 unchanged.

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

## Decisions as built

- **The fake's restore is a method, not a script key.** `Adapters::Fake#restoring(tab_id, polls)` is called from a test's `before_resume` (the hook the resume tests already use to close a tab): the tab stops being alive, its agent comes back idle with its queued actions dropped (the spike: a turn cut off is not resumed), and `await_agent` answers `:back` when `polls <= grace / 0.5`, else `:lost`. No clock tick passes while it waits, so script order is unchanged. A per-tab script key would have needed the harness to know tab ids before the run.
- **The agent is matched by `name` or by the basename of `argv[0]`.** Linux truncates a process name to 15 characters and an agent run by an interpreter shows the interpreter's name, so a foreground process whose `argv[0]` basename is the agent also counts (and a `name` equal to the agent's first 15 characters).
- **`agent_name` ignores quoted text when looking for `;`, `&&`, `||`, `|`**, so `claude --append-system-prompt 'a; b'` is still one command named `claude`. A command `Shellwords` cannot split is treated as having no name (the shell rule).
- **The waiting line is said on every adoption attempt**, before the wait: `wf: waiting for <role>'s agent in tab <label> (up to 15s)`. The adapter does not report whether it had to wait, and a resumed tab that is back answers on the first poll, so the line costs nothing then.
- **`adopt` now comes before the tab check**, since `await_agent` does the `tab_exists?` itself (herdr) or answers from `alive?` (the base class, and the fake, whose closed tabs are not alive). `adopt` on a tab that turns out lost is harmless: the new tab gets a new pane id.
- **`Herdr#alive?` shares the process-info read with `await_agent`** (`process_info`, nil on `pane_not_found`); its rule is unchanged.
- **`server_up?` is false on any failed herdr call** (`CommandError`) and raises `Adapter::Error` only when herdr is not on PATH. An unparseable answer also raises `Adapter::Error`, as every herdr call does; 08 can't tell it from herdr missing by class.
- **Addendum (code review): an agent started through a launcher is back too.** Matching only the launched program's name missed an agent run as `npx some-agent`, `uv run agent` (once uv has handed off to the interpreter) or a wrapper script that execs `claude`: the foreground never shows that name, so every resume waited the grace, called the tab lost and opened a duplicate. `await_agent` now also takes a tab as back when its foreground group is not the shell's, holds a process that is not a shell (`sh`, `bash`, `zsh`, `fish` and kin), and is the same group on two polls in a row. A matching name still answers on the first poll. The two-poll rule keeps a passing process (the spike saw `bash` for one poll before pi) from counting, at a cost of one 0.5 s poll for launcher-started agents; the shell-only rule keeps a restored pane that shows only its shell, or a `bash` launching the agent, from counting during the grace. A command with no single name (`export X=1; claude`) keeps the old rule: any foreground but the shell.
