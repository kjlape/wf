# 10: paused runs resume in the daemon

Status: not started.

- **Depends on:** 05 (the `resume` op), 06 (paused runs, `StopFlag#clear!`). **Parallel with:** 08, 09, 12 (wave 2).
- **Size:** S, est ~90 LOC (bottom-up ~60 × 1.5). **Axis:** operation (resume after a stop).
- **Files:** new `lib/wf/daemon/commands/resume.rb`; `lib/wf/daemon/commands/start.rb` (clear the stop request; count paused runs).

**Job:** When the machine is back from a planned reboot, the owner starts the daemon and resumes every paused run with one command, and each goes on from the step after its pause in the daemon, wherever it ran before, observed via `wf: resumed 4 runs (...)` and each log's `run.resumed` then `run.started{cause: resume}`.

## Goal

Pitch section 5. Paused runs stay paused through any number of reboots until the owner resumes them; a start after a graceful stop recovers nothing on its own (08 recovers only `running` runs, never paused ones).

## Behavior

- **`wf daemon start`** (01's command): first `StopFlag#clear!`; after the daemon answers, counts paused runs on the machine (`Stores.machine`, state `:paused`) and adds `; <n> runs are paused (wf daemon resume --all, or wf tui)` when there are any, as the pitch shows.
- **`wf daemon resume <run>`** (`<run>@<project>`, or a plain id when it is unique on the machine): refuses a run that isn't paused (`r-x is <state>; only a paused run is resumed here (a stale one: wf resume --background)`), refuses while a stop request is set (`wf is stopping; wf daemon start first`), refuses without a daemon. Otherwise `Resume.target` (the run's recorded dir and root) and `Resume.prepare`'s checks, then `{"op": "resume", ...}`; prints `wf: resumed r-91c0@example/game`.
- **`wf daemon resume --all`**: every paused run on the machine, oldest pause first, each independently; prints `wf: resumed <n> runs (<list>)` and one line per refusal. Exit 1 if any was refused.
- The resumed run is the daemon's from then on (a registry entry), even if a terminal ran it before the pause.

## Tests

- `test/daemon_resume_test.rb` (daemon in a thread, fixture child, runs paused through 06's harness):
  - two runs paused at a boundary (one had been a terminal run): `wf daemon resume --all` resumes both in the daemon; each log has `run.resumed` then `run.started{cause: resume}` then `step.entered` for the step after the pause; both reach `done`;
  - a run paused waiting on the owner: resumed, the owner's answer is then taken;
  - `wf daemon resume <stale run>` is refused naming `wf resume --background`; an ended run is refused;
  - with a stop request set: refused;
  - `wf daemon start` with a leftover request removes it and says `2 runs are paused`.
- `rake test` passes.

## Done when

After 06's pause, `wf daemon start` says how many runs are paused and `wf daemon resume --all` carries each on in the daemon from the step after its pause to `done`; and `rake test` passes.

## Deployment

Not applicable: new commands; nothing resumes unless the owner asks.
