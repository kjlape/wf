# 11: the daemon restarts onto a new version

Status: done.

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

## Decisions (made while building)

- **The version check is the caller's, in `Daemon::Version`** (new `lib/wf/daemon/version.rb`, required from `daemon.rb` beside `stopping`). `Version.other(env, current: VERSION)` returns the running daemon's version from `daemon.json` when it is not this wf's, else nil (no daemon, a stale `daemon.json` whose lock is free, the same wf); it reads the file, not the socket, so the TUI's top line (13) can call it on every repaint. `Version.note(theirs)` is status's text. The status op is unchanged: an old daemon is exactly the one that can't know a newer wf was installed after it started, so only the caller can compare.
- **The status line keeps the pid:** `daemon    running since 08:58 (wf 0.2.0, pid 4242; this wf is 0.3.0: wf daemon restart)`.
- **`--timeout <dur>`** is accepted as `wf daemon stop` reads it (else `[daemon] stop_timeout`, else none; a bad one exits 64 before anything is written). `Command::USAGE`'s restart line says so (`lib/wf/daemon/command.rb`, outside the slice's list). No `--now`: a restart that kills is a stop then a start.
- **The stop's exit code gates the start:** anything but 0 (a kill, ctrl-c, a daemon that refused the stop) exits 1 with the stop's own summary and starts nothing.
- **Start is 10's `Commands::Start`, its line left out** (its `out` is swapped for a `StringIO`; its errors still go to `err`): restart's own line says where the daemon is. Then `ctx.status`'s version is compared once: `Start` has already waited for an answer, and a daemon that answers on the wrong version will not change.
- **Resuming goes through 10's class methods** (`Resume.ready!`, `Resume.paused { |p| p[:stop] == id }`, `Resume.resume`), not `resume_paused`, since restart checks each run before resuming it and prints its own line: `wf: the daemon is on wf <v>; resumed <n> runs (<list>)`, the list left out when nothing was resumed. A refused resume prints 10's `wf: <run> not resumed: <reason>` and the others go on.
- **"Can't carry on"** (owner question 3's default): `Resume.bound` under this wf raising `DSL::Error` (a pin to a newer wf, a DSL error), or a pin with `Migrate.behind?`, whose reason is `workflow.rb is pinned to wf <pin>; wf migrate prints the steps to <v>` (`wf run`'s warning). Any other refusal (untrusted, a gone directory, ...) is left to the resume path, which names it without a `run.not_resumed`: the owner can fix those and resume.
- **`run.not_resumed`** is appended with `author: "runner"`, as every runner event (unsigned, D4), under `Store#hold_run`; a run someone else holds is said `stays paused: <reason> (not recorded: ...)`. It is printed `wf: <run>@<project> stays paused: <reason>` on stderr.
- **Exit 1 when any run was left paused** (stays paused or refused), as `wf daemon resume --all` exits 1 on a refusal; the daemon is still up on the new wf.
- **Tests** (`test/daemon_restart_test.rb`): the "install" is a temp `WF_BIN_DIR` whose `wf` shim runs `test/fixtures/wf-daemon-child`; the old shim exports `WF_TEST_VERSION`, which the fixture puts in place of `Wf::VERSION` (`remove_const`, `const_set`), and `wf self-update` is rewriting the shim, as the real one rewrites it in place. The daemons are real detached processes (`wf daemon start` with no unit), so the restart's stop and start are the owner's; teardown SIGKILLs the daemon's group and every registry child. The terminal run is a thread of the test process, as in 10's tests.
- **Addendum (review): a restart that had to kill still starts.** The gate above left the daemon down and the stop request set after a timeout's kills, while the stop's lines said the killed runs were "recovered at the next start". Now kills alone do not gate the start: once the stop's wait has run to its end, the daemon took the stop (or none was running) and it is down (`Stopping#startable?`), restart starts the daemon, which clears the request and recovers the runs it held that were killed, and resumes the runs this stop paused as before. It still exits 1, as `wf daemon stop` does after a kill. Ctrl-c, a daemon that refused the stop, or one still up holding a run that was not stopped start nothing, exit 1. Tests: `test_a_restart_that_had_to_kill_starts_the_daemon_and_resumes_what_it_paused` (replaces `..._exits_1_before_starting`) and `test_a_restart_whose_stop_was_interrupted_starts_nothing`.

## Deployment

Not applicable beyond the command itself. The owner's real `self-update` then `restart` is on 15's checklist.
