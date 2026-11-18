# 01: replay to the open step

Status: done. `wf resume <run>`, `Replay` and `Resume`, `Runner#resume`, `diverged`, the run view's `resumed <n>×`, AT-10, `test/resume_test.rb` and `test/resume_cli_test.rb`. Choices as built are in DECISIONS (cycle resume 01). A started open step is refused until 02 and 03.

## Goal

When the runner dies between two steps, the owner runs `wf resume <run>` and the run carries on. The finished steps are not done again, and it is the same run, with the same log and worktree. This is the thinnest resume: the step that was open when the runner died had not started anything yet (no `turn.started`, no `script.started`), or its result had been accepted and the next `step.entered` was never written. 02 and 03 handle a step that had started.

## Behavior

- **`wf resume <run>`** (`lib/wf/cli.rb`). It loads the run's events, and refuses with no event written when:
  - the run is not stale: it is live (`Store#live?`), or it ended (`run <run> ended <cause>; only a stale run can be resumed`, decision A1);
  - the bound source is not trusted (decision B1; the usual `wf trust <digest>` line);
  - the run has a worktree and the recorded path is missing or belongs to another repo (decision F1);
  - the workflow binds an owner and the owner key's `key_id` is not the recorded `principal.bound` one;
  - the open step had started (`turn.started` or `script.started` after its `step.entered`): `run <run> was in step <name> when its runner died; resuming a started step comes in a later wf` (lifted by 02 and 03).
  It then holds the run's lock (`Store#hold_run`), the way `wf run` holds a claimed one, and runs `Runner#resume`.
- **`Runner#resume(run:)`** (`lib/wf/runner.rb`):
  - It loads the definition from the bound blob (`Loader.load_source(store.blob(digest), trust:, display: "workflow.rb")`) and the workflow from `workflow.bound.workflow`.
  - It rebuilds what `start` holds in memory, from the log only: the request, the workspace (worktree path, branch, base, group, the subdir from the invocation dir), the pins from `script.pinned` (never re-pinned), and the owner key.
  - It appends `run.started{host, pid, cause: "resume", runner_version, request_ref}` and says `run <run> resumed: workflow <name>, <n> steps from the log`.
  - It runs the block through `RunContext` as `start` does, and ends through the same `finish`.
- **Replay in `Runner#perform`:** while the call count is below the number of steps the run has left, a call is answered from the log. It is checked against the recorded `step.entered` (decision C), `@last` is set from the recorded report, and the same frozen `Result` is returned (`step`, `exit`, text from the blob, `ref`). No event is written and no executor runs. The call that reaches the open step performs it without a second `step.entered`. If that step's report was already accepted, it returns that report as the result. A step with nothing started is performed as usual.
- **Divergence:** a call that does not match, or a block that ends or halts before the open step, ends the run `blocked`, reason `diverged`, with the message from decision C. `wf show` and the inbox show it like any `halted` block (`MESSAGE_REASONS` in `lib/wf/projection.rb`).
- **`Runner#projection` while replaying** folds the events up to the step being answered, so `entries`, `cap!` and `shows!` see what they saw the first time. After the replay it folds the whole log again.
- The projection takes a second `run.started` as it is (state `running`). The run view's header gains `resumed <n>×` when the log has a `cause: resume` (`lib/wf/views/run.rb`).
- README gets `wf resume <run>`. DECISIONS gets A1, B1, C and F1 as built. LEAKS §16 gets an addendum: the rule is now checked by step name and exits when a run is resumed.

## Tests

- `test/resume_test.rb` (runner level, the fake adapter, a log made by a real `Runner#start` that is stopped mid-run, by an executor that raises `Interrupt` before `finish`, with the trailing `run.ended` dropped):
  - stopped after `build` reported and before `review`'s `step.entered`: the resume writes `run.started{cause: resume}`, then `review`'s `step.entered` from `build`, and never prompts `build` again;
  - stopped right after `review`'s `step.entered`: no second `step.entered`, and `review` runs;
  - `entries(:build)` during the replay returns what it did the first time (a loop that breaks on `entries(:build) == 2`);
  - a `step.entered` with different exits, a different next step name, and a block that returns early: each ends `blocked`/`diverged` with the message;
  - each refusal above writes no event.
- `test/resume_cli_test.rb`: `wf resume` on a live run, an ended run, an untrusted bound digest and an unknown run, with exit codes and messages.
- **AT-10: a run resumed between steps.** Workflow: AT-6's build, verify and review. The harness runs it until `verify` has reported, then stops the runner (no `run.ended`) and resumes with a new runner over the same store and fake adapter. Expected events: AT-6's up to `verify`'s `step.reported`, then `run.started{cause: resume}`, then `review` as in AT-6, then `run.ended{cause: done}`. One `build` prompt in all. Projection `state: done`. If the harness needs a way to stop a run mid-way (`stop_after:` in `script.yml`), that is a harness change, and it goes in LEAKS §9's addendum.
- AT-1 to AT-9 pass unchanged.

## Done when

A stale run stopped between steps is resumed by `wf resume`, finishes without redoing a step, a divergent block is blocked rather than replayed, AT-10 passes, and `rake test` passes.
