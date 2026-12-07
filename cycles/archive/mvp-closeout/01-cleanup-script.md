# 01: a workflow's cleanup script

Status: done (cleanup :name, run by the runner on every ending and by wf clean for runs it never ran for).

## Goal

A workflow can name a cleanup script, and wf makes sure it runs once a run is over, however the run ended. Today a workflow can tear down what it set up only from its own Ruby, as a step before each `halt` and after delivery. A run that is killed, crashes, is interrupted, or ends `agent_unseen` never reaches that step, so a per-run environment (a client app's Docker cluster) outlives the run, and the owner removes it by hand.

## Behavior

- **Declared at the top of `workflow.rb`**, as anything the runner must know ahead of time: a cleanup names a declared script collaborator. For example, `script :teardown, run: "bin/teardown"` and then a declaration that makes `:teardown` the run's cleanup. Choose the declaration's shape; keep it one line, with no new DSL beyond it, and say what was chosen in DECISIONS.
- **The runner runs it when the run ends**, whatever the cause: done, a workflow `halt`, blocked, an error (`agent_unseen` included), or an interrupt (Ctrl-C). It runs after the last step and before `run.ended`, in the run's worktree, with the same JSON a script step gets on stdin plus how the run is ending. It's recorded in the log like a script step, so `wf show` shows it.
- **`wf clean` runs it for a run whose runner never did**: a run killed with `kill -9`, or a machine that went down. It runs before the worktree is removed. `wf clean --dry-run` says it would run it.
- **It runs at most once per run.** A workflow whose own steps already tore down is fine: the cleanup script must be safe to run again, and the docs and the onboarding skill say so.
- **A failed cleanup is reported, not fatal.** It doesn't change how the run ended. `wf clean` keeps a worktree whose cleanup failed, and says so, unless `--force`.
- **A workflow without a cleanup** behaves exactly as today.
- The onboarding skill (`skill/wf-onboard/SKILL.md`) tells agents to declare a cleanup when a workflow sets up anything that outlives a process.

## Tests

- DSL: the declaration names a declared script; a cleanup that names nothing or a non-script is refused at load, naming the line.
- Runner: a run ending done, halted, blocked, errored and interrupted each runs the cleanup once, before `run.ended`, with how the run ended in its input. A workflow with no cleanup appends nothing new.
- `wf clean`: an ended run whose log has no cleanup runs it and then cleans; one whose log has it doesn't run it again; a failed cleanup keeps the worktree unless `--force`; `--dry-run` runs nothing.
- `wf resume` of a stale run doesn't run the cleanup until the resumed run ends.
- AT-1 to AT-11 pass unchanged.

## Done when

A run killed mid-step and then cleaned with `wf clean` has run its workflow's cleanup exactly once, a run that ends any other way has run it exactly once without `wf clean`, `rake test` passes, and DECISIONS and LEAKS record the declaration and the new event.
