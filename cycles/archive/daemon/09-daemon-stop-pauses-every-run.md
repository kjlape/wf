# 09: daemon stop pauses every run

Status: done.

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

## Decisions (made while building)

- **`Stopping.begin(env, why:, clock:)` returns a `Stopping`**, whose `#request` is the stop request and `#daemon` the daemon's answer to the stop op (nil when none was running). It reads the daemon's `status` first, while it still answers, so it knows which runs the daemon holds (`held`, `[root, run]`); then it writes the flag, then sends `stop`. `Stopping.new(env, request:, daemon:, held: [], clock:, kill: Kill.method(:run))` is public, for 11 and for tests.
- **`#wait(timeout:, out:)` returns the exit code** (0, or 1 when it killed, was interrupted, or the daemon refused the stop). `--now` is `timeout: 0`, one path. Ctrl-C is handled inside `wait` (`Interrupt`), so restart gets it too. The runs it watches are the machine's live runs at the start plus any that turn live while it waits (a run that passed its start check just before the flag); the daemon's children are among them, since they hold their runs' locks, so the stop needs nothing from 05's registry but `status`'s `held` for wording.
- **Lines.** Counts are pluralized (`1 run`, `2 runs`, `1 step`). A run's line is reprinted only when its outcome changes, as `<run>@<project>   <workflow>   <outcome>`: `paused (after <step>)`, `paused (waiting on the owner)`, `ended <state>`, or `stale: its runner exited without pausing` (a runner from before 06, or a crash). The waiting line is printed when the number of live runs changes, not every second. With kills the summary says `wf: <n> runs paused, <k> stopped mid-step; ...`; without a daemon, `the daemon was not running`; a daemon that refused the op (one from before 09), `the daemon did not stop (<error>)`, exit 1. `<what was running>` is `Views::Daemon.doing` (with its age).
- **The poll is `clock.sleep(1)`** through the context's clock, so tests drive it with a `FakeClock` whose tick sleeps briefly and the timeout runs on fake seconds.
- **`Kill.run` sends SIGSTOP to the runner first**, so it can't start a script between the read of its children and its SIGKILL. It does nothing (nil) when nobody holds the run's lock (the pid there may be anyone's by now), or when the lock names this process. It waits for the script groups after SIGTERM by polling (`kill 0`) and SIGKILLs only those still there after 5 s, so a stop with several runs doesn't wait 5 s each. Injectable: `kill:`, `proc_dir:`, `grace:`, `clock:`. A run whose kill returns nil is named `not stopped: its lock names no runner wf can signal` and not waited on.
- **The daemon side** is `Daemon#request_stop(id:, why:)`, `#stop_request` (`{"id", "why"}`, what `status` answers as `stopping`), `#children` (05's `Children`; reconciled at the merge, `#drained?` counts its live child pids with `Children#count`, so a requested stop ends the loop only once every child has paused or been killed and reaped, and the stop op answers `held` as that count), `#drained?` and `#stopping_error`. `Server#answer` refuses `start` and `resume` while stopping before it looks the op up (`Server::REFUSED_WHILE_STOPPING`), so 05's ops need no check of their own. `Server#serve` ends on `stopping? || drained?` and joins the connection threads (up to 2 s each) so the stop op's own answer is written before the daemon exits.
- **`wf daemon status`** prints `daemon    stopping (<why>) (wf <v>, pid <n>)` during a stop, in place of `running since`.
- **`--timeout`** is parsed before anything is written; a bad one exits 64 with `wf: --timeout <rule>`. A bad config file exits 1 with its own message.
- **Tests.** The terminal runs are real `wf run` processes (`test/fixtures/wf-terminal-run`: the CLI with the real clock and the fake adapter, over script-only and owner-step workflows), so the stop can kill them; the test's teardown stops each runner, then kills its script groups and its group. Without 05 there is no daemon child or registry: the daemon-held wording is tested by `Stopping.new(held:)`, the daemon's children by stubbing `Daemon#children`, and `wf run --background` refused by sending `start`/`resume` ops to a stopping daemon. When 05 merges, its tests should add: a daemon child paused by the stop, its registry entry gone; one killed by `--now`, its entry kept. (Done at the merge: the tests stub `Children#count` in place of `Daemon#children`, and `test/daemon_stop_held_runs_test.rb` covers both.)
- **Addendum (follow-up): each poll reads a run's lock before its log.** It read the log first, so a run that paused and exited between the two reads was never printed as paused (the loop ended on it not being live) or was printed `stale`, while the summary counted it paused. A runner appends its last event before it lets go of its lock, so a run seen not live has its outcome in the log read after. Test: `test_a_run_that_pauses_between_a_poll_and_its_live_check_is_said_to_have_paused`.
- **Addendum (review): the loop reads its wake bytes.** `request_stop` writes a byte to the wake pipe and nothing read it, so `IO.select` returned at once on every pass and the loop spun (tick and reap without pause) until the last child paused. `Server#serve` now drains the pipe (`read_nonblock` until it would block) whenever it is ready. Test: `test_while_stopping_the_loop_ticks_at_its_normal_rate`.
- **Addendum (review): a daemon holding a run that was not stopped is not waited on.** A run whose kill returns nil (EPERM, an unreadable lock pid, the lock naming this process) ended the watch, but the stop then waited with no limit for the daemon, which never exits while it holds that run's child. Once any run is not stopped, the wait for the daemon is bounded (`Stopping::UNSTOPPED_GRACE`, 5 s on the clock, room for the daemon to reap what did stop); a daemon still up then is said plainly, `wf: <n> runs paused, <k> not stopped; the daemon is still up, holding <run>: once its runner has exited, the daemon stops`, exit 1 (the request stays, so it does stop then). The summary counts `not stopped` apart from `stopped mid-step`. Test: `test_a_daemon_left_holding_a_run_that_was_not_stopped_is_not_waited_on`.

## Deployment

- **Order:** after 06, so every runner the stop asks pauses; a runner from before 06 (an older install still running) ignores the request and the stop waits for it to end, or the timeout kills it.
- **Rollback:** revert; `rm <d>/stop.json` lifts a stop by hand.
- **Post-deploy verification:** in the simulation (14).
