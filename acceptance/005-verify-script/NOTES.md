# AT-5: a scripted verify step

Breadcrumb for iteration 3 (the script contract, rung R4 for one step). After
the agent's `build`, `step :verify, by: :tests` runs the project's test
command, declared at the top of the file as `script :tests, run: "bin/test"`, with JSON on stdin (run, workflow, step, request,
worktree, cwd). Exit 0 means `done`, 2 `escalate`, anything else `failed`.
Its stdout, in full, is the step's result. The runner authors the
`step.reported`, so a script step ends on the same event as an agent step.

`bin/test` is pinned at run start (`script.pinned{script: tests}`, before
any agent works). Iteration 5 (decision A) moved the script to a top-level
declaration, so the runner knows it before the workflow block runs; that
changed this AT's `workflow.rb` and the `script.pinned` payload, with the
owner's agreement. A changed verifier is refused, not run. That case is covered in
`test/script_step_test.rb`.

The `step.entered` into `verify` records `script: true` (run r-777d, after
the owner's review). Runner events are unsigned, so the projection accepts a
runner-authored `step.reported` only in a step marked that way; this AT's
expected events gained that one field.

The `step.entered` into `build` records `script: false`
(cycle run-lifecycle 02, owner's decision A1): an agent or human step never
takes a runner `step.reported`.
The `step.entered` into `done` has no collaborator and records no `script` key.
This AT's expected events gained that one field; nothing else changed.
