# 11: the daemon restarts onto a new version

Status: not started.

- **Depends on:** 09 (stop), 10 (start clears the request; resume). **Parallel with:** 13 (wave 3).
- **Size:** S, est ~110 LOC (bottom-up ~75 × 1.5). **Axis:** operation (restart).
- **Files:** new `lib/wf/daemon/commands/restart.rb`; `lib/wf/daemon/commands/status.rb` (the version mismatch note).

**Job:** When the owner has run `wf self-update`, they see that the daemon is on the older wf and move it onto the new one with one command that resumes only what that restart paused, observed via `wf daemon status`'s `(wf 0.3.0; this wf is 0.4.0: wf daemon restart)` and, after `wf daemon restart`, `daemon running ... (wf 0.4.0)`.

## Goal

Pitch section 6 and done check 5.

## Behavior

- **`wf daemon status`**: when `daemon.json`'s `version` differs from this wf's `VERSION`, the daemon line ends `(wf <theirs>; this wf is <ours>: wf daemon restart)`.
- **`wf daemon restart [--why <text>]`** (default why `restart`): 09's stop with a stop id it keeps (honouring `--timeout`/config the same way; a kill makes it exit 1 before starting); then 10's start (which clears the request; the unit's `ExecStart` is the shim `self-update` rewrote, so systemd starts the new version; a detached daemon is spawned from this wf's bin dir); waits until `status` answers with this `VERSION`, else `wf: the daemon came back on wf <v>, not <ours>` exit 1; then resumes exactly the runs whose latest `run.paused.stop` is that id, through 10's resume path.
- **A run the new wf can't carry on** stays paused (owner question 3's default): before asking the daemon to resume it, restart loads its bound source (`Resume.bound`) under this wf; a load error (pinned to a newer wf, a DSL error) or a pin behind migration steps (`Migrate.behind?`) appends `run.not_resumed{by: "daemon", cause: "restart", reason: <"workflow.rb is pinned to wf 0.2.0; wf migrate prints the steps to 0.4.0" or the load error>}` under `Store#hold_run`, and lists it `stays paused: <reason>`. The inbox shows it paused with `not resumed:` (02).
- Prints `wf: the daemon is on wf <v>; resumed <n> runs (<list>)`.

## Tests

- `test/daemon_restart_test.rb` (a recording systemd, or detached start with `wf_argv` pointing at two fixture "installs" whose `VERSION` differs: the fixture reads a version override from env, since `Wf::VERSION` is a constant):
  - status with an older daemon prints the mismatch note;
  - restart pauses two daemon runs and one terminal run, the daemon comes back on the new version, and exactly those three are resumed; a run paused by an earlier stop stays paused;
  - a paused run whose bound workflow pins a version behind migration steps stays paused with `run.not_resumed{cause: "restart"}` and the inbox's `not resumed:` line;
  - a daemon that comes back on the old version: exit 1, nothing resumed.
- `rake test` passes.

## Done when

`wf daemon status` names a version mismatch, and `wf daemon restart` stops gracefully, brings the daemon back on this wf's version and resumes only the runs it paused, leaving a run its new wf can't carry on paused with the reason; and `rake test` passes.

## Deployment

Not applicable beyond the command itself. The owner's real `self-update` then `restart` is on 15's checklist.
