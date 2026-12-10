# 06: the runner keeps a run the daemon cannot take

Status: not started; its shape waits on the owner's Q2 (the handover), 00-overview.md.

- **Depends on:** 02. **Parallel with:** 03, 04, 05; 07 shares `runner.rb` and `cli.rb` in other methods (wave 2).
- **Size:** S, est ~80 LOC (bottom-up ~55 × 1.5) under Q2 A; ~20 under Q2 B (the refusal comes before the runner lets go). **Axis:** business rule (the failure path).
- **Files:** `lib/wf/runner.rb` (the handover's refusal branch); `lib/wf/cli.rb` (`run` and `resume`: take the lock again and carry on after a refused handover).

**Job:** When the daemon can't take a run at the moment of handover (it is stopping, it shut down, its child refused), the terminal's runner keeps the run and says so, and the run goes on in the terminal, observed via `wf: the daemon could not take r-c41a (<its error>); r-c41a stays in this terminal` `[[OWNER Q2]]` (the pitch's "says so", wording to confirm), the run still live, and `wf detach` reporting the same reason.

## Goal

This closes the failure 02 leaves open: a run left stale, held by nobody, when the daemon answers `ok: false` after the runner let go. The pitch says "A run is never left with nobody holding it." The flock and `Resume.prepare`'s live check already keep it from being held by two.

## Behavior

- `[[OWNER Q2]]`, under the recommended A: on a refusal or no answer, the runner takes the lock again with `Store#hold_run`, which refuses if anyone else took it meanwhile. It carries on as `wf resume` does in the same process: `Resume.prepare` and a new `Runner#resume` with the same adapter and env. Since `CLI#run`'s `claim_run` block has returned by then, the retake sits in `CLI#run`/`#resume` around the hold, not inside `Runner`.
  - The log then has the detach event followed by a terminal `run.started{cause: resume}`. 05's history line must not claim the move happened: it reads "moved" only when the resume after it came from the daemon's child. The event or its payload `[[OWNER Q3]]` may need a field for this, such as `run.started.daemon: true` or a `run.detach_failed`.
- If someone else holds the lock when the runner tries to take it back (a TUI resume in the window), it says `r-x is now held by another runner` and exits 0. The run is never held by two.
- Under Q2 B: the daemon's refusal arrives while the terminal still holds the lock. The runner removes the request, says the line, and continues where it was, with no retake.
- The request is removed in every branch, so the runner doesn't try again at the next safe point.

## Tests

- `test/detach_handover_test.rb`: a daemon whose `resume` op refuses (a stop requested in the daemon, or an injected spawner that exits 1). The terminal runner prints the line, the run stays live in the same process and reaches `done` there, and the log has no daemon `run.started`.
- A lock taken by another process during the window: the runner says so and exits 0. The other holder carries the run on.

## Done when

A refused handover leaves the run live in its terminal with the reason printed, by both the runner and `wf detach`, a run taken by someone else meanwhile is never held twice, and `rake test` passes.

## Deployment

Not applicable. Rollback: revert; 02's behavior (the run left for `wf resume --background`) comes back.
