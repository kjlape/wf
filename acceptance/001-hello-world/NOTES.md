# AT-1: hello-world

Breadcrumb for the adoption contract: a four-line workflow file runs one agent
step end to end. The agent is launched in its own tab, gets a rendered prompt
once idle, posts `wf done`, and the run ends `done`.

Also guards the hello-world budget: `workflow.rb` must stay at 4 non-blank,
non-comment lines. If that budget breaks, stop and talk to the owner.

The `step.entered` into `build` records `script: false`
(cycle run-lifecycle 02, owner's decision A1): an agent or human step never
takes a runner `step.reported`.
The `step.entered` into `done` has no collaborator and records no `script` key.
This AT's expected events gained that one field; nothing else changed.
