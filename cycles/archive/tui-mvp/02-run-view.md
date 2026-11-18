# 02: the run view, and `wf show <run>`

Status: done (r-dcfc).

## Goal

The TUI's run screen, as a pure function plus a plain-text command. It replaces reading `wf events` by hand to see what a run did.

## Behavior

**`Wf::Views::Run.build(store, run:, now:)`** returns:

- **header:** run, workflow, state (with `stale` when no runner holds the lock), current step, turns, worktree (path, branch, base), and blocked reason.
- **steps:** one row per `step.entered`, oldest first. Each row has the step, who performs it (the role, `script <name>`, or a human), the trigger it was entered on, its outcome (exit, or `open`), its duration, and a `ref` for the result blob.
- **sessions:** role, tab, pane, last status.
- **anomalies:** as in `wf status`.
- **tail:** the last 20 events, each with seq, age, type, author, and a one-line summary of its payload.

**`wf show [run]`** (the latest run when none is given) prints those sections. **`wf show <run> <ref>`** prints one blob in full, where `<ref>` is a step row's ref or any `*_ref` from the log. A sha prefix of at least 8 characters is enough, but only when it is unique.

`wf status` stays as it is.

## Tests

- `Views::Run.build` over AT-7's log (build it by running the AT harness): the step rows include the bounce back to build and the owner's two answers, the human rows are marked human, and durations come from `ts`.
- A stale run gets the `stale` state.
- `wf show`: the section order, a blob by its full ref and by a unique prefix, and refusing an ambiguous or unknown prefix with exit 1.

## Done when

`wf show r-777d` tells the story of that run (two rounds, the owner's `changes`, then `approve`) without `wf events`, and `rake test` passes.
