# AT-3: a rejected post is invisible

Breadcrumb for the write path being the gate. The agent first posts an exit the
step does not declare (`maybe`); the CLI rejects it with code 65 and records
nothing, so the event stream is identical in shape to AT-1. The agent then
posts `done` and the run completes. `expect_post_results` checks the fake agent
saw 65, then 0.

The `step.entered` into `build` records `script: false`
(cycle run-lifecycle 02, owner's decision A1): an agent or human step never
takes a runner `step.reported`.
The `step.entered` into `done` has no collaborator and records no `script` key.
This AT's expected events gained that one field; nothing else changed.
