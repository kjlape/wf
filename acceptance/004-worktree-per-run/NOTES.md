# AT-4: a worktree per run

Breadcrumb for iteration 2 (git as a module). One opt-in line, `worktree`,
gives each run its own git worktree on branch `wf/<run>`, created from `HEAD`
at run start and recorded as `worktree.created` (with the resolved commit).
The agent's session opens with its cwd in that worktree, and `WF_WORKTREE`
names it. Without the line (AT-1 to AT-3) nothing changes.

The harness also checks on disk: the recorded path is a real linked worktree
of the test repo, on the recorded branch and head, and every launch's cwd is
inside it.

The `step.entered` into `build` records `script: false`
(cycle run-lifecycle 02, owner's decision A1): an agent or human step never
takes a runner `step.reported`.
The `step.entered` into `done` has no collaborator and records no `script` key.
This AT's expected events gained that one field; nothing else changed.
