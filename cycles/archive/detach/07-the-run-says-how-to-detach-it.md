# 07: the run says how to detach it

Status: done (2026-12-10, branch `detach-07`). `rake test`: 1206 runs, 0 failures.

- **Depends on:** 02. **Parallel with:** 03, 04, 05, 06 (wave 2).
- **Size:** S, est ~30 LOC (bottom-up ~20 × 1.5). **Axis:** entry method (discovering detach from the run's own terminal).
- **Files:** `lib/wf/runner.rb` (`start`'s `say "run #{run} started: workflow ..."`, `:160`; `resume`'s `:192`); `lib/wf/cli.rb` (`run`, `resume`: tell the runner it is in a terminal).

**Job:** When the owner starts a run in a terminal, the first line says how to move it to the daemon, observed via `wf: r-c41a started (fix); wf detach r-c41a moves it to the daemon` in the terminal and not in a daemon child's log.

## Goal

Pitch section 2's start-up line, so nobody needs to know the trick.

## Behavior

- A foreground `wf run` prints the pitch's line in place of today's `run <run> started: workflow <name>`. Only `test/daemon_background_test.rb` matches the old text, and it runs a daemon child, which keeps the old line.
- `wf resume` in a terminal adds the same hint after its `resumed: workflow ...` line. The pitch only says "when a foreground run starts"; a terminal resume is a foreground run too.
- A daemon child (spawned with stdin from `/dev/null`, `lib/wf/daemon/spawner.rb:50`) doesn't print the hint. How the runner knows it is a child is the builder's choice: `WF_DAEMON_RUN` is set only for new runs, so a resume child needs its own marker, such as a variable the Spawner sets.
- 08 adds the key (Ctrl-\) to this line.

## Tests

- `test/runner_test.rb` (or the acceptance harness's `log`): a terminal start prints the hint, and a run built as a daemon child doesn't. `test/daemon_background_test.rb` unchanged.

## Done when

A foreground `wf run` and `wf resume` print the hint, daemon children don't, and `rake test` passes.

## Deployment

Not applicable: an output line. Rollback: revert.
