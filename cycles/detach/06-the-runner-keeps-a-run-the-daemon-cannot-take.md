# 06: the runner keeps a run the daemon cannot take

Status: not started; ready to build after 02 (Q2 decided: release, then resume; take the lock back on a refusal).

- **Depends on:** 02. **Parallel with:** 03, 04, 05; 07 shares `runner.rb` and `cli.rb` in other methods (wave 2).
- **Size:** S, est ~80 LOC (bottom-up ~55 × 1.5). **Axis:** business rule (the failure path).
- **Files:** `lib/wf/runner.rb` (the handover's refusal branch); `lib/wf/cli.rb` (`run` and `resume`: take the lock again and carry on after a refused handover).

**Job:** When the daemon can't take a run at the moment of handover (it is stopping, it shut down, its child refused), the terminal's runner keeps the run and says so, and the run goes on in the terminal, observed via `wf: the daemon could not take r-c41a (<its error>); r-c41a stays in this terminal`, the run still live, and `wf detach` reporting the same reason.

## Goal

This closes the failure 02 leaves open: a run left stale, held by nobody, when the daemon answers `ok: false` after the runner let go. The pitch says "A run is never left with nobody holding it." The flock and `Resume.prepare`'s live check already keep it from being held by two.

## Behavior

- On a refusal or no answer, the runner takes the lock again (with the `detach` field and the traps still installed, 02) with `Store#hold_run`, which refuses if anyone else took it meanwhile. It carries on as `wf resume` does in the same process: `Resume.prepare` and a new `Runner#resume` with the same adapter and env. Since `CLI#run`'s `claim_run` block has returned by then, the retake sits in `CLI#run`/`#resume` around the hold, not inside `Runner`.
  - The log then has `run.detached` followed by a `run.started{cause: resume}` from the same pid. 05 reads that as "the move didn't happen" (a daemon child has another pid), so no new event or field is needed.
- If someone else holds the lock when the runner tries to take it back (a TUI resume in the window), it says `r-x is now held by another runner` and exits 0. The run is never held by two.
- The detach flag is cleared in every branch, so the runner doesn't try again at the next safe point. A later signal starts a new attempt.

## Tests

- `test/detach_handover_test.rb`: a daemon whose `resume` op refuses (a stop requested in the daemon, or an injected spawner that exits 1). The terminal runner prints the line, the run stays live in the same process and reaches `done` there, and the log has no daemon `run.started`.
- A lock taken by another process during the window: the runner says so and exits 0. The other holder carries the run on.

## Done when

A refused handover leaves the run live in its terminal with the reason printed, by both the runner and `wf detach`, a run taken by someone else meanwhile is never held twice, and `rake test` passes.

## Deployment

Not applicable. Rollback: revert; 02's behavior (the run left for `wf resume --background`) comes back.
