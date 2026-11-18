# 03: the default step cap

Status: not started.

## Goal

A safety net in the gem: no run enters the same step more than `max_step_entries` times, whatever its Ruby does. A runaway loop then ends blocked after a few rounds instead of never.

## Behavior

- **A new limit,** `max_step_entries`, defaults to 5 (overview decision A). It is set like the others: `limits max_step_entries: 8` in the block, from that point on. `nil` turns it off. Anything other than nil or a positive integer is an error naming the file and line.
- **The check** happens in the runner's `perform`, before the `step.entered` is appended. If `entries(name)` already equals the cap, the run ends `run.ended{cause: blocked, reason: step_limit, message: "step <name> would be entered a <n+1>th time (max_step_entries <n>)", rc: 1}`. The extra entry is never recorded, and no agent turn starts.
- **Where it shows:** the views treat `step_limit` like `halted` (iteration 01): they show the message.

## Tests

- Unit: a workflow whose Ruby loops forever (a reviewer that always answers `changes`, with a fake script of 5 rounds) ends blocked, reason `step_limit`, after exactly 5 `build` entries, with all of the fake's entries played.
- `limits max_step_entries: 2` stops it at 2, and `nil` turns the cap off (assert that it gets past 5 with a 6-round script).
- An invalid value is an error naming `workflow.rb:<line>`.
- AT-1 to AT-7 pass unchanged.

## Done when

A runaway `fix`-shaped loop stops at the cap in a test, the message appears in `wf inbox`, and `rake test` passes.
