# 04: detach waits for a running script

Status: done (2026-12-10, branch `detach-04`). `rake test`: 1199 runs, 0 failures.

- **Depends on:** 02. **Parallel with:** 03, 05, 06, 07 (wave 2).
- **Size:** S, est ~45 LOC (bottom-up ~30 × 1.5). **Axis:** simple vs complex (the move is deferred, not immediate).
- **Files:** `lib/wf/detach.rb` (the waiting answer, and a second `wf detach` that changes nothing).

**Job:** When the owner detaches a run whose script step is running, they're told it will move when the script ends and which step and command it is, and a second `wf detach` changes nothing, observed via `wf: r-20d4 is running a script (verify_3: bin/test); it moves to the daemon when the script ends`, then the run moving at the boundary after `script.ended`.

## Goal

The pitch's script case without touching the script. The runner already moves at the next boundary (02's `perform_live` check). A script holds the runner in `t.join` (`lib/wf/script_runner.rb:30`) and nothing interrupts it. What's missing is what `wf detach` says, and that asking twice doesn't hurry or duplicate anything.

## Behavior

- The open script is read from the log: the current step's `script.started` without a `script.ended`. That's `Views::Daemon.open_script` (`lib/wf/views/daemon.rb:35`), reused rather than copied.
- With a script open, `wf detach` signals the runner (02) and, as decided (Q6), prints the line above and exits 0 at once, without waiting for the move.
- A second `wf detach` prints the same line. Its signal only sets the flag that is already set, so nothing changes: no second `run.detached`, no second handover.
- At the boundary after the script, 02's handover runs. `run.detached` records `step` as the step after the script's (`waiting: null`).

## Tests

- `test/detach_test.rb`: a log with an open `script.started` and a live lock (a held lock file in the test, with the `detach` field, whose pid is a process the test spawned): the line and exit 0, without waiting.
- `test/detach_handover_test.rb`: a script step that blocks on a file the test releases. After two `wf detach` calls, `script.ended` and `step.reported` come first, then one `run.detached`, then the daemon's `run.started{cause: resume}`.

## Done when

`wf detach` on a run in a script step prints the waiting line with the step and command, a second call changes nothing, the run moves after `script.ended`, and `rake test` passes.

## Deployment

Not applicable. Rollback: revert; `wf detach` then waits silently (02's wait) and may time out on a long script, while the run still moves after it.
