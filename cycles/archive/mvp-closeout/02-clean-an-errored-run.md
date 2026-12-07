# 02: clean an errored run

Status: done (wf clean reads ended from the log; an errored run is cleaned with --force).

## Goal

`wf clean` treats a run that ended in error as ended. Today `Clean::ENDED` lists an `interrupted` state the projection never produces (a run's state is `run.ended`'s cause: done, blocked or error), so every errored run, a Ctrl-C included, is refused as "stale (no run.ended ...)", even with `--force`, though its log has a `run.ended`. ROADMAP lists it under "Known bugs".

The fix is one commit on branch `fix-clean-error` (de7dbb0): clean reads "ended" from the log, leaves an errored run alone with its reason until the owner abandons it with `--force`, and marks the known bug fixed. The branch is behind master. Bring that change onto this iteration's branch (cherry-pick or rebuild it), resolve conflicts with master and with 01's cleanup, and keep its tests.

Reviving an errored run (a `wf resume` for errored runs, not only stale ones) is not this iteration. The owner leans toward it, and it needs its own pitch.

## Behavior

- `wf clean` leaves an errored run alone without `--force`, saying `left alone: ended in error (<reason>); --force cleans it`, and cleans it with `--force <run>`, as it cleans any other ended run.
- An errored run with a cleanup (01) runs it when `--force` cleans it, if its log doesn't have it already.
- The message for a run with no `run.ended` still says stale, and only for such runs.
- ROADMAP's known bug says fixed, and how.

## Tests

- The `fix-clean-error` commit's tests, passing on master's code.
- An errored run, its cleanup not yet run: `wf clean --force <run>` runs the cleanup once, then cleans.

## Done when

`wf clean --force` cleans an interrupted run's worktree, branch and tab, the message names the real state, `rake test` passes, and the known bug is marked fixed.
