# 08: the daemon recovers its runs

Status: done.

- **Depends on:** 01, 02 (the projection knows `run.recovered`, `run.not_resumed`), 04 (adoption waits for a restored agent), 05 (registry, spawner, `resume` op). **Parallel with:** 09, 10, 12 (wave 2).
- **Size:** M, est ~170 LOC (bottom-up ~115 × 1.5). **Axis:** workflow step (start after a crash).
- **Files:** new `lib/wf/daemon/recovery.rb`; `lib/wf/daemon.rb` (`#boot` calls recovery), `lib/wf/daemon/ops/status.rb` (the `herdr` field), `lib/wf/cli.rb` (`resume`: `--recover`), `lib/wf/runner.rb` (`resume(run:, recover: false)`: the `run.recovered` event).

**Job:** When the machine comes back from a power loss or a crash, the daemon carries on every run it held from its current step (rerunning an open script step, adopting the agent herdr restored), and leaves a run it can't carry on stale with the reason, observed via `run.recovered` in each run's log and `not resumed: <reason>` in `wf inbox` for the one it couldn't.

## Goal

Pitch section 3 and overview D4, D7. Recovery is `wf resume` called by the daemon: the daemon decides which runs and when; the child does the rest.

## Behavior

- **`Daemon::Recovery#call`**, from `Daemon#boot`, in a thread so `status` answers meanwhile:
  1. For each registry entry: the run ended or paused → delete the entry; live (another process holds its lock) → watch it, as 05's reaper does for a non-child; running and not live → a candidate. Nothing outside the registry is ever recovered (No Go).
  2. If any candidate: wait for herdr (`Adapters::Herdr#server_up?`, each second, no limit; built with the entry's env). `status` answers `"herdr": "waiting"`, then `"up"`. herdr not found: `"unknown"`, go on.
  3. For each candidate, independently (one failing doesn't stop the others): the `resume` op's path with `recover: true`: spawn `resume <run> --recover` in the entry's dir with the entry's env, and log `recovering <run>@<project>` to the daemon's output.
- **`wf resume <run> --recover`** (for the daemon; not in USAGE): as `wf resume`, but:
  - any refusal before the run is taken (`Resume::Refused`, `Loader::Untrusted`, an adapter error at bind, a missing worktree, `DSL::Error`) is appended as `run.not_resumed{by: "daemon", cause: "recover", reason: <the refusal's first line>}` under `Store#hold_run` (taken and released just for it), then the refusal is printed, exit 1;
  - otherwise `Runner#resume(run:, recover: true)`.
- **`Runner#resume(recover: true)`**: after `rebuild`, before `run.started{cause: "resume"}`, appends `run.recovered{by: "daemon", step:, kind:, rerun:, last_event_at:}`: `step` and `kind` from the log's open step (script, agent, owner, or nil between steps), `rerun` true for an open script step whose `script.started` has no `script.ended`, `last_event_at` the last event's `ts` before this resume. Everything after is `wf resume` unchanged: replay, rerun the script, adopt the agent's tab when `await_agent` says `:back` (04), else reopen it with the log so far.
- **Daemon logs:** `recovered <run>@<project> (<kind> <step>)` or `not recovered <run>@<project>: <reason>`.
- A run whose workflow ends it `diverged` during the replay is not this slice's: it ends `blocked` as any resume does.

## Tests

- `test/daemon_recovery_test.rb` (a daemon in a thread with the fixture child; registry entries written by hand over logs from the acceptance harness's `stop_after`):
  - an entry whose run is stale in a script step: the daemon spawns `resume <run> --recover` in its dir; the log gets `run.recovered{kind: "script", rerun: true}`, a second `script.started`, and the run ends `done`; the entry is gone;
  - stale in an agent turn whose fake tab is still there: `run.recovered{kind: "agent", rerun: false}`, `session.opened{adopted: true}`, no second launch;
  - stale with its worktree removed: `run.not_resumed{cause: "recover", reason: "...worktree ... is gone..."}`; the inbox shows it stale with `not resumed:`; the other candidate still recovers;
  - an entry whose run is paused or ended is deleted and not spawned; a run not in the registry but stale is left alone;
  - herdr wait: with a `server_up?` stub false for 3 ticks, `status` answers `"herdr": "waiting"` and nothing is spawned until it turns true.
- `test/resume_test.rb`: `Runner#resume(recover: true)` writes `run.recovered` with each `kind`; `recover: false` writes none (AT-10, AT-11 unchanged).
- `rake test` passes.

## Done when

After a daemon child is SIGKILLed mid-script and mid-agent-turn and a new daemon starts, both runs get `run.recovered`, the script step is rerun, the agent's tab is adopted, both reach `done`; a run that can't be carried on is stale with `run.not_resumed` and its reason in `wf inbox`; and `rake test` passes.

## Decisions (made while building)

- **Where boot blocks, and where it doesn't.** `Daemon#boot` builds `Daemon::Recovery` and calls `#start`: the registry sweep (drop ended and paused entries, skip live ones, collect candidates) runs synchronously, before the socket serves, so no `start` or `resume` request can race it; the herdr wait and the resumes run in a thread. `status` reads `Daemon#herdr` (`Recovery#herdr`). On the way out, `Daemon#hold` kills that thread, as SIGTERM leaves children where they are.
- **herdr is probed only when there is a candidate.** With nothing to recover, `status` keeps answering `"herdr": "unknown"`. The probe is `Daemon.new(herdr_up: ->(env) { bool })`, default `Adapters::Herdr.new(env:, invocation_dir: Dir.pwd).server_up?`, called with the daemon's env merged with the first candidate's entry env; `herdr_poll:` (1 s) is the pause between probes. `Adapter::Error` (herdr not found, or an unparseable answer: 04 can't tell them apart) means `"unknown"` and recovery goes on. The wait ends early when the daemon stops.
- **One at a time.** Candidates are resumed in turn through `Server::OPS["resume"]`, each waiting for its `run.started` (or its child's refusal) as the op does; a refusal or an exception is logged and the next one goes on. The daemon's lines are `wf: recovering <run>@<project>`, `wf: recovered <run>@<project> (<kind> <step>)` (the parenthesis holds whatever of kind and step the `run.recovered` names, and is left out when neither) and `wf: not recovered <run>@<project>: <the child's last line>`.
- **An entry that can't be recovered stays.** The resume op puts the previous entry back on a refusal (05), so the next daemon start tries again (and records another `run.not_resumed` if it fails again). A cause that goes away, such as herdr missing at boot, then recovers on a later start.
- **The daemon records one refusal itself:** a child that can't be spawned (the entry's directory is gone: `wf: could not start <wf>: ...`) runs no `wf resume` to record why, so recovery appends the `run.not_resumed` with that message.
- **`run.not_resumed`** is written by `Daemon::Recovery.not_resumed!(store, run, message)`, used by `CLI#resume --recover` and by the daemon: author `runner`, `reason` the message's first line without a leading `wf: `. It holds the run's lock just to append, and records nothing when the run has no log, is live (the hold fails), or is no longer running (ended, paused). Every exception `wf resume` already rescues counts as a refusal, including `Runner::Error` (a stop request: `wf is stopping ...`) and `Store::Error`; an `Adapter::Error` raised by `bind!` in `Runner#resume`'s rebuild escapes before `@run` is set, so it too is recorded, after its hold is released.
- **`--recover` is read only on the plain `wf resume <run>` path**, the one the daemon spawns (in the entry's dir with `WF_STATE_DIR`). `<run>@<project>` and `--background` ignore it. Not in USAGE.
- **`run.recovered`'s fields come from the log (`Replay#recovered`).** `step` is the open step (the last `step.entered` that is not `done`), even when its report was accepted before the crash; `nil` before the first step. `kind` is `script` for a `script: true` step with no `step.escalated`; otherwise the role of the last `turn.started` or `session.opened` in it (`owner` for the owner, else `agent`); `nil` when the step shows neither (the runner died right after `step.entered`). `rerun` is true for a script step whose last `script.started` has no `script.ended` after it. It comes after `run.resumed` (never both: paused runs are not recovered) and right before `run.started{cause: "resume"}`.
- **Test support outside the file list:** `AcceptanceRun#recover` (passes `recover: true` to the resuming runner); the fake adapter's `open_tabs` takes `{tab, pane, status, env, queue}` for a tab an earlier process launched whose agent is still at work; the fixture child's agent posts go through `WritePath` with the tab's env (they were dropped before). `lib/wf/replay.rb` gained `#recovered`.
- **With 09's graceful stop (reconciled at the merge).** Recovery calls `Server::OPS["resume"]` directly, past `Server#answer`'s refusal while stopping, so it checks for a stop itself (`Recovery#halted?`): SIGTERM, the stop op (`Daemon#stop_request`), or a stop request for this boot in `stop.json` (which a child would refuse to start under, recording a misleading `run.not_resumed`). A stop ends the herdr wait and starts no further resume; a resume already under way is let finish, and its child pauses or ends as any other. The candidates not reached keep their registry entries and are recovered at the next start (they were never paused: they are still crashed runs). `Daemon#drained?` also waits for `Recovery#done?`, so the daemon never exits, and kills the recovery thread, between a resume's spawn and its child being counted. A graceful stop leaves nothing to recover (paused children's entries go when they are reaped, and the sweep drops paused entries); a child killed by `--now` keeps its entry and the next `wf daemon start` (which clears the stop request) recovers it. Tests: the three stop cases in `test/daemon_recovery_test.rb`, and start-after-stop and `--now`-then-start in `test/daemon_stop_held_runs_test.rb`.

## Deployment

Not applicable to roll out separately: it acts only on registry entries the daemon wrote (05). Rollback: revert; entries stay and are listed as stale.
