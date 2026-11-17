# AT-5: a scripted verify step

Breadcrumb for iteration 3 (the script contract, rung R4 for one step). After
the agent's `build`, `step :verify, by: :script, run: "bin/test"` runs the
project's test command with JSON on stdin (run, workflow, step, request,
worktree, cwd). Exit 0 means `done`, 2 `escalate`, anything else `failed`.
Its stdout, in full, is the step's result. The runner authors the
`step.reported`, so a script step ends on the same event as an agent step.

`bin/test` is pinned at run start (`script.pinned`, before any agent
works). A changed verifier is refused, not run. That case is covered in
`test/script_step_test.rb`.
