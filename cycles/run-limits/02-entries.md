# 02: `entries(:step)`

Status: not started.

## Goal

A workflow's Ruby can count how many times this run has entered a step, read from the log and never from Ruby variables. So a loop can cap its own rounds, and a resumed run (roadmap 6) would get the same count.

## Behavior

- **`entries(name)`** in a workflow block returns the number of runner-authored `step.entered` events with `to == name` in this run's log. That count includes the current entry when the step is the current one, and it is 0 for a step never entered.
- The projection counts it as bookkeeping (`entered: {name => count}`), and `to_h` is unchanged. `RunContext#entries` reads it through the runner's projection. It never keeps its own counter.
- `name` takes a Symbol or a String. A name that is not a valid step name is an error naming the file and line. An unknown but valid name returns 0, because a step does not exist until it is called.

## Tests

- In a `loop` that bounces once (AT-7's shape, with a fake owner), `entries(:build)` is 0 before the first `step :build` call, 1 after it, and 2 after the second. `entries(:approve)` is 0 before the first approve step.
- The count ignores agent-authored `step.entered` events, which are inert by the authority rule.
- A cap written in Ruby before the step call, `halt "…" if entries(:build) >= 3`, lets 3 rounds run and halts at the start of the 4th, before its `step.entered build`. So the log has exactly 3 `build` entries.

## Done when

`entries` works from `workflow.rb`, the cap example above works in a test, and `rake test` passes.
