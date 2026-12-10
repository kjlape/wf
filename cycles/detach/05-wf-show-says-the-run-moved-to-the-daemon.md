# 05: wf show says the run moved to the daemon

Status: not started; waits on the owner's Q3 (the event and its wording in `wf show`), 00-overview.md.

- **Depends on:** 02. **Parallel with:** 03, 04, 06, 07 (wave 2).
- **Size:** S, est ~35 LOC (bottom-up ~20 × 1.5). **Axis:** entry method (reading the history).
- **Files:** `lib/wf/views/run.rb` (`Header`, `build`, `header_lines`, `resumed`).

**Job:** When the owner looks at a run that was detached, `wf show` (and the TUI's run screen, which renders the same header) says when it moved to the daemon and doesn't count the move as a resume after a crash, observed via a header line such as `detached: 2026-12-10 14:02 to the daemon` `[[OWNER Q3]]`.

## Goal

The pitch says the history records the move, "and when. It isn't recorded as a crash or as stale." 02's event already shows in `wf show`'s event tail (`lib/wf/views/run.rb:198`), but the tail holds only the last events. This slice gives the move a line of its own in the header, where `resumed:`, `paused` and `not resumed:` are.

## Behavior

- The header gains the latest detach's time (local, `%Y-%m-%d %H:%M`, as `paused_text` prints) and `[[OWNER Q3]]` its wording (recommended: `detached: <when> to the daemon (<via>, at <step>)`), when the log has one.
- `resumed: n×` (`:84`) `[[OWNER Q3]]`, recommended: counts only the `run.started{cause: resume}` events that don't follow a detach event.
- `Views::Run` stays pure (built from the events).

## Tests

- `test/run_view_test.rb`: a hand-built log with a detach event and its `run.started{cause: resume}`: the header line, `resumed:` absent. A log with a crash resume and a detach: `resumed: 1×` and the detach line.

## Done when

`wf show` on a detached run prints the detach line, doesn't count the detach as a resume, and `rake test` passes.

## Deployment

Not applicable: a view. Rollback: revert.
