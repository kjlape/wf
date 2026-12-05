# 09: daemon stop pauses every run

Status: not started.

- **Depends on:** 01, 03 (`stop_timeout`, `Config.duration`), 06 (runners pause on a request). **Parallel with:** 08, 10, 12 (wave 2).
- **Size:** M, est ~190 LOC (bottom-up ~125 × 1.5). **Axis:** operation (stop).
- **Files:** new `lib/wf/daemon/commands/stop.rb`, `lib/wf/daemon/stopping.rb` (watching live runs and their lines), `lib/wf/daemon/kill.rb`, `lib/wf/daemon/ops/stop.rb`; `lib/wf/daemon/server.rb` (the loop exits when stopping and childless), `lib/wf/daemon/ops/status.rb` (the `stopping` field).

**Job:** When the owner runs `wf daemon stop --why "kernel update"` before a planned reboot, every live run on the machine (in the daemon or in a terminal) finishes its current step and pauses, then the daemon stops, and the owner sees what it's waiting on meanwhile, observed via the pitch's progress block and each run's `run.paused{why: "kernel update"}`.

## Goal

Pitch section 4 and overview D5, D6, D12. The runners do the pausing (06); this slice asks for it, waits, and enforces the timeout.

## Behavior

- **`wf daemon stop [--why <text>] [--timeout <dur>] [--now]`**:
  1. `StopFlag#write!(why:)` (id `s-xxxx`).
  2. The daemon, if running: `{"op": "stop", "id", "why"}`. From then on its `start` and `resume` ops refuse (`the daemon is stopping (<why>)`), and its loop exits 0 once it has no child left.
  3. Prints `wf: pausing <n> runs; no new steps will start`, then one line per live run on the machine (`Stores.machine`, `Views::Daemon.run_line`), and reprints a line whenever a run's state changes (`paused (after review)`, `paused (waiting on the owner)`, `ended done`).
  4. While any run is live: `wf: waiting on <n> steps; ctrl-c leaves the rest to finish, wf daemon stop --now stops them`, polled each second.
  5. When none is live and the daemon has exited (or there was none): `wf: <n> runs paused; the daemon stopped. wf daemon start, then wf daemon resume --all`. Exit 0.
- **Timeout:** `--timeout` (via `Config.duration`), else `Config#daemon_stop_timeout`, else none. When it runs out, the runs still live are killed as `--now` kills them.
- **`--now`:** after writing the request, each live run is killed at once with `Daemon::Kill.run` (D6) and listed `stopped mid-step (<what was running>); recovered at the next start` for a daemon-held run, or `stopped mid-step; it is stale: wf resume --background <run>@<project>` for a terminal one. Exit 1.
- **Ctrl-C:** leaves the request in place, prints `wf: left the rest to finish; they pause as their steps end`, exit 1.
- **`Daemon::Kill.run(store, run)`**: pid from the run's lock file (`<pid> <run>`); for each pid in `/proc/<pid>/task/*/children` whose process group is its own pid, `kill(TERM, -pgid)`; `kill(KILL, pid)`; after 5 s, `kill(KILL, -pgid)` for any still there. Every `ESRCH` ignored. No `/proc`: the runner alone.
- **`Daemon::Stopping`** splits the command in two, so the TUI (13) can start a stop without waiting: `.begin(env, why:)` does steps 1 and 2 and returns the request; `#wait(timeout:, out:)` does 3 to 5. The command is `begin` then `wait`.
- **`status`** answers `stopping: {id, why}` while a stop is under way; `wf daemon status` prints `daemon    stopping (<why>)`.
- The stop request stays after the stop; `wf daemon start` removes it (10), and a reboot makes it stale (boot id, 06).

## Tests

- `test/daemon_stop_test.rb` (fake clock where possible; a daemon in a thread with the fixture child; a terminal run as an in-process runner holding its lock in a thread with a `StopFlag` on the same temp root):
  - a daemon-held run in a script step and a terminal run in an owner step: `wf daemon stop --why "kernel update"` prints the pausing line and both run lines; the owner-step run pauses at once (`waiting: "owner"`), the script run after its script exits; both logs have `run.paused{why: "kernel update"}` with the same `stop` id; the daemon exits; exit 0; the daemon-held run's registry entry is gone (paused);
  - while stopping, `wf run --background` is refused with `the daemon is stopping (kernel update)`, and a terminal `wf run` with `wf is stopping`;
  - `--timeout 1s` against a script that sleeps 60 s: the script's process group and the runner are killed, no `script.ended`, no `run.paused`, the registry entry stays (for 08), exit 1, and the line says it will be recovered;
  - `--now` the same, at once;
  - `[daemon] stop_timeout = "1s"` in config acts as `--timeout 1s`;
  - no daemon running and one terminal run: it pauses, exit 0, the message says the daemon wasn't running.
- `test/daemon_kill_test.rb`: a real child `ruby -e` runner stand-in that spawns `sh -c 'sleep 60'` in its own group: both gone after `Kill.run`.
- `rake test` passes.

## Done when

`wf daemon stop --why "kernel update"` waits for a running script step and an agent turn to finish, pauses a daemon run and a terminal run with that reason, stops the daemon and exits 0; `--timeout`/`--now` kill a longer step so that the run is stale and its registry entry kept; and `rake test` passes.

## Deployment

- **Order:** after 06, so every runner the stop asks pauses; a runner from before 06 (an older install still running) ignores the request and the stop waits for it to end, or the timeout kills it.
- **Rollback:** revert; `rm <d>/stop.json` lifts a stop by hand.
- **Post-deploy verification:** in the simulation (14).
