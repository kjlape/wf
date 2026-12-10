# 02: a run waiting on the owner moves to the daemon

Status: not started; ready to build after 01 (Q1 signal, Q2 release-then-resume, Q3 `run.detached`, Q6 decided, 00-overview.md).

- **Depends on:** 01. **Parallel with:** none (wave 1).
- **Size:** M, est ~195 LOC (bottom-up ~130 × 1.5). **Axis:** workflow step (the runner's safe points: between steps, an owner step's wait).
- **Files:** new `lib/wf/detach_signal.rb` (the SIGUSR1 trap and the flag it sets, a sibling of `lib/wf/daemon/stop_flag.rb`); `lib/wf/store.rb` (`Store#hold` can write the lock as `<pid> <run> detach`); `lib/wf/runner.rb` (`initialize` takes `detach_check:`, `perform_live`'s check, a `Detach` unwind beside `Pause` in `conclude`, the handover); `lib/wf/executors/human.rb` (the poll loop, beside `pause_if_stopping!`); `lib/wf/projection.rb` (the new event in the no-state list, `:330`); `lib/wf/detach.rb` (signal the runner, wait for the move, print); `lib/wf/cli.rb` (`run` and `resume` install the traps, ask for the lock's `detach` field and pass `detach_check:`).

**Job:** When a terminal run is between steps or waiting on the owner and the owner runs `wf detach <run>`, the terminal's runner hands the run to the daemon and frees its terminal, and the daemon goes on from the same step, observed via `wf: r-c41a is now in the daemon (example/notes, fix, at approve)`, the terminal's `wf: r-c41a detached to the daemon; this terminal is free` and exit 0, and the run reaching `done` after the owner's answer, with the daemon holding it.

## Goal

The handover itself, in the two simplest places: the step boundary and an owner step's wait loop. Both already read the stop flag (`lib/wf/runner.rb:273`, `lib/wf/executors/human.rb:31`). The daemon's side is the existing resume path: the open owner step is waited on again with no new prompt (`Runner#perform_open`, `lib/wf/runner.rb:247`).

## Behavior

- **Reaching the runner (Q1):** `CLI#run` and `CLI#resume` trap SIGUSR1 (`via: "command"`; the TUI's key runs `wf detach` too, slice 10) before they take the lock, in every runner (daemon children too, so a stray signal never kills one). The trap only sets a flag (`Wf::DetachSignal`) and does nothing else. Then they hold the lock with the third field, `<pid> <run> detach`, which says the runner can be detached; 01 refuses a lock without it. `wf detach`, after 01's checks pass, sends SIGUSR1 to the lock-file pid.
- `Runner.new(detach_check:)` (nil never detaches, so the test constructors are unchanged) reads the flag. `Runner#detach_if_asked!(waiting:)` raises `Runner::Detach`, an `Exception` like `Pause` so the workflow's Ruby can't rescue it, at the boundary (`waiting: nil`, right after `pause_if_stopping!`) and in `Executors::Human`'s loop (`waiting: "owner"`).
- **The handover (Q2, release then resume):** `conclude` rescues `Detach` and then:
  1. Appends `run.detached{by: "owner", via, step, waiting}` under its lock (Q3).
  2. Leaves `Store#hold`.
  3. Sends the `resume` op with its own `@env.slice(*Daemon::ENV_KEYS)` and the run's root and `run.started.dir`.
  4. On `ok` (the daemon child's `run.started{cause: resume}` is the agreement), clears the flag, prints `wf: <run> detached to the daemon; this terminal is free` and exits 0. No `run.ended`, and the cleanup doesn't run (the run hasn't ended).
  5. On a refusal, 02 only says so and leaves the run for `wf resume <run> --background`. Taking the lock back and carrying on is 06.
- **`wf detach` waits (Q6):** after signalling, it polls the run's log for up to about 30 s (the op itself waits up to 30 s) until a `run.started{cause: "resume"}` from another pid follows `run.detached`. Then it prints the pitch's two lines (`is now in the daemon (<project>, <workflow>, at <step>)` and `follow it with: wf show <run>@<project>, or wf tui`). If nothing comes in time, it says the runner didn't hand the run over and exits 1; the flag stays set in the runner, which still moves at its next safe point.
- **The projection:** `run.detached` changes no state (`lib/wf/projection.rb:330`). AT-1 to AT-11 pass unchanged: a run that is never detached writes exactly today's events.
- **Edges:** a signal that arrives during the last step lets the run end `done` (`enter(DONE)` isn't a boundary, as with pause). `wf detach` then prints `has ended`. While a stop is requested, the stop wins: pause is checked first. A second signal while the flag is set changes nothing.

## Tests

- `test/detach_handover_test.rb` (the daemon in a thread with the `test/fixtures/wf-daemon-child` fixture and the fake adapter, as `test/daemon_background_test.rb` runs it; temp `XDG_STATE_HOME`). The terminal runner is a process the test spawns, as `test/runner_signal_test.rb` does, so the signal is real; every process signalled is one the test spawned:
  - a terminal runner waiting on an owner step: `wf detach` → `run.detached{via: "command", waiting: "owner"}`, then `run.started{cause: resume}` from the daemon's child, terminal runner rc 0, no `run.ended`, no second `turn.started`. The owner answers through `Actions::Answer`, and the run ends `done` in the daemon;
  - between steps (requested during a script step whose next step is an owner step): the script's `step.reported`, then `run.detached{waiting: null}`, then no `step.entered` from the terminal runner;
  - the lock file of a terminal runner reads `<pid> <run> detach`;
  - `Wf::DetachSignal`'s trap only sets the flag (a unit test: no I/O, no lock, no log from the handler);
  - the lock is never held by two runners. The child's `Resume.prepare` live check is the guard, and the test asserts the child's `run.started` comes after the terminal runner left `Store#hold`.
- `test/pause_test.rb`, the ATs and `test/runner_signal_test.rb` pass unchanged.

## Done when

A terminal run waiting on the owner, or between steps, moves to the daemon on `wf detach`. Both processes print their lines, the terminal's exits 0, the daemon's child carries the run to `done`, the log has `run.detached` and no `run.ended` from the terminal, and `rake test` passes.

## Deployment

Not applicable: nothing asks a runner to detach until someone runs `wf detach`, and a runner that is never signalled behaves as today. A runner from before this slice doesn't advertise `detach` in its lock, so `wf detach` refuses it (01) and never signals it. Rollback: revert; a log with the new event still folds once the projection knows it (keep that line on revert).
