# 05: wf show says the run moved to the daemon

Status: done (2026-12-10, branch `detach-05`). `rake test`: 1202 runs, 0 failures.

- **Depends on:** 02. **Parallel with:** 03, 04, 06, 07 (wave 2).
- **Size:** S, est ~35 LOC (bottom-up ~20 × 1.5). **Axis:** entry method (reading the history).
- **Files:** `lib/wf/views/run.rb` (`Header`, `build`, `header_lines`, `resumed`).

**Job:** When the owner looks at a run that was detached, `wf show` (and the TUI's run screen, which renders the same header) says when it moved to the daemon and doesn't count the move as a resume after a crash, observed via the header line `detached: 2026-12-10 14:02 to the daemon (via wf detach)`.

## Goal

The pitch says the history records the move, "and when. It isn't recorded as a crash or as stale." 02's event already shows in `wf show`'s event tail (`lib/wf/views/run.rb:198`), but the tail holds only the last events. This slice gives the move a line of its own in the header, where `resumed:`, `paused` and `not resumed:` are.

## Behavior

- The header gains `detached: <when> to the daemon (via <route>)` for the latest `run.detached` whose move happened. `<when>` is local, `%Y-%m-%d %H:%M`, as `paused_text` prints. `<route>` names `via`: `command` → `wf detach` (the TUI's `D` included), `key` → `Ctrl-\`. Owner-approved wording.
- The move happened when the `run.started{cause: resume}` after `run.detached` has another pid than the runner that detached (the `run.started` before it). 06's retake is the same process, so it keeps the pid, and no detached line is shown for it.
- `resumed: n×` (`:84`) doesn't count a `run.started{cause: resume}` that directly follows a `run.detached`, whether the daemon took the run or 06's runner kept it.
- `Views::Run` stays pure (built from the events).

## Tests

- `test/run_view_test.rb`: a hand-built log with `run.detached{via: "command"}` and a daemon child's `run.started{cause: resume}` (another pid): `detached: ... to the daemon (via wf detach)`, `resumed:` absent. `via: "key"` gives `via Ctrl-\`. A log with a crash resume and a detach: `resumed: 1×` and the detach line. A detach followed by a same-pid resume (06): no detached line, `resumed:` absent.

## Done when

`wf show` on a detached run prints the detach line, doesn't count the detach as a resume, and `rake test` passes.

## Deployment

Not applicable: a view. Rollback: revert.
