# 07: the run view in the TUI

Status: done (r-a200).

## Goal

See what a run did, and read its results, without leaving the TUI. This renders `Views::Run` (iteration 02).

## Behavior

- **`v` on any inbox entry,** or **`r` for a list of all runs** (newest first, with state), opens the run view: the header, the step rows, the sessions, the anomalies and the event tail, polled live like the inbox.
- **Enter on a step row** opens its result blob in a scrollable pager. A long verify output or review must be readable in full. Esc goes back.
- **From the run view of a `waiting` run you own,** `a` opens the answer form (iteration 06) for it.

## Tests

- `App#update`: the inbox → run view → blob pager → back navigation, the runs list, and `a` from a waiting run.
- The pager scrolls a blob longer than the screen, and the last line is reachable.
- `Frame.build` for one run view, with the header, step rows and pager lines exactly `width` wide.

## Done when

The owner can follow a dogfood run from the TUI and read its review in full, and `rake test` passes.
