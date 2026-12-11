# 10: the daemon polls the hooks

Status: done.

- **Depends on:** 02. **Parallel with:** 03, 05, 07, 09, 11, 12 (wave 2). **Lane:** E (daemon).
- **Size:** S, est ~90 LOC (bottom-up ~60 × 1.5: the loop with per-hook timers and back-off ~45, boot and stop ~5, log lines ~10; analogue: daemon 08's `Recovery` thread). **Axis:** entry method (the always-on path, beside `wf hooks poll`).
- **Files:** new `lib/wf/daemon/hooks_loop.rb`, `lib/wf/daemon.rb` (`boot`: start it; `hold`'s `ensure`: stop it; one `require_relative`), README (its subsection). Tests: new `test/daemon_hooks_test.rb`.
- **Decided before this slice starts** (overview P5, P8).

**Job:** When the daemon is running, the owner's questions go out and their answers come back without anyone running `wf hooks poll`, observed via the daemon log's `hooks: github forwarded 1` lines and the fake adapter's request log in a daemon test.

## Goal

Pitch decision 8's first half.

## Behavior

- **`Daemon::HooksLoop.new(daemon, out:, interval: 30, cap: 300, sleeper:)`**: `#start` reads `Config.load(env).hooks` and the owner key once; no hooks: logs nothing and returns; no owner key: logs `wf: hooks: no owner key; run wf owner init` once and returns. Else one thread per hook, each running `Hooks::Pass#run` then sleeping its interval: 30s after success; after a failure 60, 120, 240, then 300s (P8), logging `wf: hooks: github failing: <reason> (next try in 120s)` on each failure and `wf: hooks: github ok again` on recovery. A pass that did something logs one line (`forwarded 1, answered 1, closed 1`); an idle pass logs nothing.
- **Stopping:** `#stop` wakes and joins the threads (the sleeper is interruptible), called from `hold`'s `ensure` beside `@recovery&.stop` (`lib/wf/daemon.rb:133`). A pass under way is let finish its current adapter call (bounded by P2's 60s timeout).
- **Config changes** take effect on `wf daemon restart` (README says so). Reloading the config live is not part of this slice.
- **A question not forwarded is not a failure** (owner decision, 02b): `Hooks::Pass#run` returns normally when the adapter refused a question (`Pass#not_forwarded`), so the next sleep is 30s, there is no `failing` line and no back-off. Only `Hooks::Failed` raised from `run` backs off. Log a refusal at most when the set of reasons changes, not every pass; `wf hooks` shows it (11).
- The pass holds the hook's state lock (P4), so a manual `wf hooks poll` meanwhile waits rather than forwarding twice.

## Tests

`test/daemon_hooks_test.rb` (a daemon in-process as `test/daemon_test.rb` does, the fake adapter, an injected sleeper): an open question is forwarded without `wf hooks poll`; a failing adapter's delays go 60, 120, 240, 300, 300 and back to 30 after a success; an adapter that refuses a question (`{error}` from `forward`) keeps the 30s interval; the log lines; no owner key logs once and starts nothing; `stop` ends the threads.

## Done when

A daemon test with the fake adapter forwards an agent's open question within one interval, a failing adapter backs off as P8 says with a log line per failure, the daemon stops cleanly, and `rake test` passes.

## Decisions (made while building)

- **Stop is bounded, not the adapter's 60s** (changes "Stopping" above, so `wf daemon stop` never hangs on a hook): sleeping threads end at once; a pass under way gets 5s (`GRACE`), then its thread is killed. `Call.run` now ends the adapter's process group when its thread is killed (TERM, KILL 2s later): popen3 would otherwise wait the adapter out, and one left running could race the next daemon's pass into a second remote item. At most about 8s. A pass cut short keeps what it did up to the call it was killed in (the state is saved after each forward, recorded answer, close and deleted item: `State#save`, a review finding); the adapters' embedded keys cover that call.
- **Any other error backs off too**, logged as `failing`, so it does not silently end the hook's thread. Only `Failed` is recorded in the hook's state, so `wf hooks` (11) does not show such an error.
- **A config or owner key that can't be read** logs `wf: hooks: not started: <reason>` and the daemon starts all the same.
- **Refusals:** the reasons are logged when they change, and nothing when they clear.
- **What a pass did** is `HooksLoop#did`; it logs only `forwarded N` until 03 and 05 add their counts there.

## Deployment

Runs in the daemon from the next `wf daemon restart` after upgrade. Rollback: remove the `[hooks.*]` tables and restart; with no hooks the loop starts nothing.
