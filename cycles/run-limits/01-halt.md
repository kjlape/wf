# 01: `halt`

Status: not started.

## Goal

A workflow's Ruby can end the run blocked, with a message saying why. The owner sees that message wherever blocked runs appear.

## Behavior

- **`halt "<why>"`** in a workflow block (`RunContext#halt`) ends the run as `run.ended{cause: blocked, reason: halted, message: "<why>", rc: 1}`. It uses the runner's existing `Halt` (`lib/wf/runner.rb`), so `ensure` blocks and the usual `finish` path run, and nothing after the call executes.
- **The message:**
  - It must be a non-empty string. Anything else is a workflow error naming the file and line, as for `step`.
  - It is cut to 300 characters, like the other reasons.
  - `message` is a new, optional `run.ended` field, present only for `halted`. AT events are unchanged.
- **The projection** keeps `blocked_reason: "halted"`. Add the message to the state as bookkeeping (`halt_message`), leaving `to_h` unchanged.
- **Where it shows:** `wf status` prints `blocked:  halted: <why>`. The inbox's `blocked` entries, `wf show`'s header and the TUI show the halt message in place of the last result text when the reason is `halted`.
- **A halt before any step** still records `workflow.bound` and `run.started`, then `run.ended`.

## Tests

- RunContext: `halt` after one step ends the run blocked with the message, and the next `step` never runs (the fake script's second entry stays unplayed, so declare it and assert on `unplayed`). A non-string or empty message is an error naming `workflow.rb:<line>`. A halt as the block's first statement ends the run blocked with no `step.entered` beyond the start.
- Views: the inbox and the run view show the halt message for a halted run, and the last result text for other blocked reasons.
- AT-1 to AT-7 pass unchanged.

## Done when

`halt` works from `workflow.rb`, its message appears in `wf inbox`, `wf show` and `wf tui`, and `rake test` passes.
