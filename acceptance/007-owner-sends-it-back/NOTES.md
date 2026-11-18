# AT-7: the owner sends the work back once, then approves it

Breadcrumb for iteration 5 (control flow in plain Ruby, and a human
collaborator). The workflow block is ordinary Ruby around `step`: a `loop`
of build, review and approve that breaks when the owner's answer is
`approve`. `human :owner` declares the owner; `step :approve, by: :owner`
asks them. There is no tab: the runner opens an owner turn whose prompt is
the question, and waits, with no timeout, for the owner's answer.

The owner answers through `wf answer <exit> [text]`, which signs the event
with the owner's ed25519 key. The key's public half is bound to the run at
start (`principal.bound`), and the projection accepts an owner
`step.reported` only when its signature checks against that key. The
harness creates a key in the test's own state directory, and plays the
`owner:` script through `wf answer`'s write path, in-process. Every
owner-authored event in this log must verify.

The first answer, `changes`, is returned to the Ruby, which loops: the run
re-enters `build`, dev's tab is reused, and dev's prompt lists the owner's
text under `## Earlier steps`. The second answer, `approve`, breaks the
loop; the block returns and the run ends `done`. `result` is the owner's
approval text (decision C: left as is for now).

`step.entered` into `approve` records `exits: [approve, changes, blocked]`,
because they differ from the default. Steps with the default exits record
none, so AT-1 to AT-6 are unchanged.

Each of its 6 agent and human `step.entered` events records `script: false`
(cycle run-lifecycle 02, owner's decision A1): an agent or human step never
takes a runner `step.reported`.
The `step.entered` into `done` has no collaborator and records no `script` key.
This AT's expected events gained that field on those 6 events; nothing else changed.
