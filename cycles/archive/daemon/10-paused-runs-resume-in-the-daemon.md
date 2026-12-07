# 10: paused runs resume in the daemon

Status: done.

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

## Decisions (made while building)

- **The entry points are class methods of `Daemon::Commands::Resume`** (in `commands/resume.rb`, so no file outside the slice's list): `Resume.paused(stores) { |paused| ... }` lists paused runs, oldest pause first, as `[qrun, paused]` pairs, keeping those the block is true for (`paused` is the projection's `{at:, by:, why:, stop:, waiting:, seq:}`); `Resume.ready!(env)` refuses while a stop is requested or no daemon runs; `Resume.resume(stores, run, env:)` resumes one paused run and returns its qualified id, or raises `Resume::Refused` with the owner's line. `Resume.new(ctx).resume_paused { |p| p[:stop] == id }` is `--all` with a filter: it prints and returns the exit code. Restart (11) calls the last; the TUI (13) calls `ready!` and `resume`. Another file reaches them with `require_relative "resume"` (as `start.rb` does).
- **Order of refusals:** the stop request, then the daemon, then the run (unknown, ambiguous plain id, not paused), then `Resume.prepare`'s checks, then the daemon's own answer. Each refusal is one line; `--all` checks the first two once and prints a refused run as `wf: <run>@<project> not resumed: <reason>`, carrying on with the others.
- **A run that is not paused** is named by its state: `live`, `stale` (running, nobody holds it), or its end (`done`, ...); every such refusal carries the hint `(a stale one: wf resume --background)`, as the slice words it.
- **`--all` with nothing paused** says `wf: no runs are paused` and exits 0.
- **`wf daemon start` clears the request before anything else**, also when the daemon is already running, and both its lines get the paused count (`; 1 run is paused` / `; <n> runs are paused (wf daemon resume --all, or wf tui)`), kept after the existing `(wf <v>, pid <n>)`.
- **Addendum (review): a start during a stop leaves the request.** Start cleared `stop.json` before it looked at the daemon, so a start while a stop was under way lifted the request the runs were waiting to see: they never paused, `wf daemon stop` waited forever and the daemon kept refusing starts. Start now reads `status` first; when the daemon answers `stopping`, it leaves the request and exits 1 with `wf: the daemon is stopping (<why>); wait for wf daemon stop to finish, or wf daemon stop --now`. With no daemon, or one that is not stopping, it clears a leftover request as before. Test: `test_start_while_the_daemon_is_stopping_refuses_and_leaves_the_request` (`test/daemon_stop_test.rb`).
