# AT-2: no result, retries exhausted

Breadcrumb for "a turn ends on a structured result, not on the agent going
quiet". An agent that goes idle without posting gets a reminder prompt
(`no_result_retries: 2`, so three turns in all), then the run ends blocked
with reason `no_result`. No `step.reported` is ever recorded.

The `step.entered` into `build` records `script: false`
(cycle run-lifecycle 02, owner's decision A1): an agent or human step never
takes a runner `step.reported`.
The `step.entered` into `done` has no collaborator and records no `script` key.
This AT's expected events gained that one field; nothing else changed.
