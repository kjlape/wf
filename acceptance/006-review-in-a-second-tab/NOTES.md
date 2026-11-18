# AT-6: review in a second tab

Breadcrumb for iteration 4 (multiple roles, one log). After `build`, a
different agent, `reviewer`, performs `review` in its own tab (`fake-tab-2`),
launched as a fresh process with no memory of the build conversation. Both
agents append to the same run log; each `step.reported` is authored by its
own role (`agent:RUN/dev`, `agent:RUN/reviewer`), and the projection keeps a
session per role.

The reviewer learns what build did from the log, not from build's session:
its first prompt has an `## Earlier steps` section with each completed
step's name, exit and result text. With a worktree, the env also carries
`WF_BASE` (the `worktree.created` head) and the section names it; that case
is covered in `test/runner_test.rb`, so this AT stays about two tabs.

The fake script plays each role from its own `roles:` entry. A post from the
wrong role's tab (rejected, 67) is covered in `test/runner_test.rb`.

Each of its 2 agent and human `step.entered` events records `script: false`
(cycle run-lifecycle 02, owner's decision A1): an agent or human step never
takes a runner `step.reported`.
The `step.entered` into `done` has no collaborator and records no `script` key.
This AT's expected events gained that field on those 2 events; nothing else changed.
