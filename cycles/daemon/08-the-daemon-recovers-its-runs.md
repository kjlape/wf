# 08: the daemon recovers its runs

Status: not started.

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

## Deployment

Not applicable to roll out separately: it acts only on registry entries the daemon wrote (05). Rollback: revert; entries stay and are listed as stale.
