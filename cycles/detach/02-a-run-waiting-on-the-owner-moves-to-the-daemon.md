# 02: a run waiting on the owner moves to the daemon

Status: not started; waits on the owner's answers to Q1 (how detach reaches the runner), Q2 (the handover), Q3 (the event) and Q6 (what `wf detach` waits for), 00-overview.md.

- **Depends on:** 01. **Parallel with:** none (wave 1).
- **Size:** M, est ~195 LOC (bottom-up ~130 × 1.5), under Q1 A and Q2 A. Q2 B adds ~60 and splits the daemon side out first. **Axis:** workflow step (the runner's safe points: between steps, an owner step's wait).
- **Files (under Q1 A, Q2 A):** new `lib/wf/detach_request.rb` (the per-run request, a sibling of `lib/wf/daemon/stop_flag.rb`) `[[OWNER Q1]]`; `lib/wf/runner.rb` (`initialize` takes `detach_check:`, `perform_live`'s check, a `Detach` unwind beside `Pause` in `conclude`, the handover); `lib/wf/executors/human.rb` (the poll loop, beside `pause_if_stopping!`); `lib/wf/projection.rb` (the new event in the no-state list, `:330`); `lib/wf/detach.rb` (write the request, wait for the move, print); `lib/wf/cli.rb` (`run` and `resume` pass `detach_check:`).

**Job:** When a terminal run is between steps or waiting on the owner and the owner runs `wf detach <run>`, the terminal's runner hands the run to the daemon and frees its terminal, and the daemon goes on from the same step, observed via `wf: r-c41a is now in the daemon (example/notes, fix, at approve)`, the terminal's `wf: r-c41a detached to the daemon; this terminal is free` and exit 0, and the run reaching `done` after the owner's answer, with the daemon holding it.

## Goal

The handover itself, in the two simplest places: the step boundary and an owner step's wait loop. Both already read the stop request (`lib/wf/runner.rb:273`, `lib/wf/executors/human.rb:31`). The daemon's side is the existing resume path: the open owner step is waited on again with no new prompt (`Runner#perform_open`, `lib/wf/runner.rb:247`).

## Behavior

- **Reaching the runner:** `[[OWNER Q1]]`. Under the recommended A: `wf detach` writes `{id, at, by: "owner", via: "command", pid}` for the lock-file pid. `Runner.new(detach_check:)` (nil never detaches, so the test constructors are unchanged) answers it. `Runner#detach_if_asked!(waiting:)` raises `Runner::Detach`, an `Exception` like `Pause` so the workflow's Ruby can't rescue it, at the boundary (`waiting: nil`) and in `Executors::Human`'s loop (`waiting: "owner"`). A request for another pid is ignored.
- **The handover:** `[[OWNER Q2]]`. Under the recommended A, `conclude` rescues `Detach` and then:
  1. Appends the history event under its lock: `[[OWNER Q3]]`, recommended `run.detached{by, via, step, waiting}`.
  2. Leaves `Store#hold`.
  3. Sends the `resume` op with its own `@env.slice(*Daemon::ENV_KEYS)` and the run's root and `run.started.dir`.
  4. On `ok`, removes the request, prints `wf: <run> detached to the daemon; this terminal is free` and exits 0. No `run.ended`, and the cleanup doesn't run (the run hasn't ended).
  5. On a refusal, 02 only says so and leaves the run for `wf resume <run> --background` (`[[OWNER Q2]]`: keeping the run is 06).
- **`wf detach` waits:** `[[OWNER Q6]]`, recommended: after writing the request, it polls the run's log (bounded; the op itself waits up to 30 s) until a `run.started{cause: "resume"}` follows the event. Then it prints the pitch's two lines (`is now in the daemon (<project>, <workflow>, at <step>)` and `follow it with: wf show <run>@<project>, or wf tui`). If the runner never answers, it says so and removes its request.
- **The projection:** the new event changes no state (`lib/wf/projection.rb:330`). AT-1 to AT-11 pass unchanged: a run that is never detached writes exactly today's events.
- **Edges:** a request that arrives during the last step lets the run end `done` (`enter(DONE)` isn't a boundary, as with pause). `wf detach` then prints `has ended`. While a stop is requested, the stop wins: pause is checked first.

## Tests

- `test/detach_handover_test.rb` (the daemon in a thread with the `test/fixtures/wf-daemon-child` fixture and the fake adapter, as `test/daemon_background_test.rb` runs it; temp `XDG_STATE_HOME`):
  - a terminal runner waiting on an owner step: `wf detach` → the event, then `run.started{cause: resume}` from the daemon's child, terminal runner rc 0, no `run.ended`, no second `turn.started`. The owner answers through `Actions::Answer`, and the run ends `done` in the daemon;
  - between steps (requested during a script step whose next step is an owner step): the script's `step.reported`, then the event, then no `step.entered` from the terminal runner;
  - a request for another pid is ignored;
  - the lock is never held by two runners. The child's `Resume.prepare` live check is the guard, and the test asserts the child's `run.started` comes after the terminal runner left `Store#hold`.
- `test/pause_test.rb`, the ATs and `test/runner_signal_test.rb` pass unchanged.

## Done when

A terminal run waiting on the owner, or between steps, moves to the daemon on `wf detach`. Both processes print their lines, the terminal's exits 0, the daemon's child carries the run to `done`, the log has the history event and no `run.ended` from the terminal, and `rake test` passes.

## Deployment

Not applicable: nothing asks a runner to detach until someone runs `wf detach`, and a runner without a request behaves as today. A runner from before this slice ignores a request (Q1 A). 01's version refusal says so first. Rollback: revert; a log with the new event still folds once the projection knows it (keep that line on revert).
