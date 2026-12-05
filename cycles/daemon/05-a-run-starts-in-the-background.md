# 05: a run starts in the background

Status: not started.

- **Depends on:** 01. **Parallel with:** 06, 07 (wave 1).
- **Size:** M, est ~190 LOC (bottom-up ~125 × 1.5). **Axis:** entry method (`--background`).
- **Files:** new `lib/wf/daemon/registry.rb`, `lib/wf/daemon/spawner.rb`, `lib/wf/daemon/ops/start.rb`, `lib/wf/daemon/ops/resume.rb`, `test/fixtures/wf-daemon-child`; `lib/wf/daemon/server.rb` (the per-tick reap), `lib/wf/daemon/ops/status.rb` (`held` from the registry), `lib/wf/cli.rb` (`run`, `resume`: `--background`, `WF_DAEMON_RUN`).

**Job:** When the owner types `wf run fix --background "..."`, the shell returns at once with the run id and the run goes on and delivers with no terminal open, the owner answering from the TUI, observed via `wf: r-c41a started in the daemon (example/notes, fix)` and the run's log ending `run.ended{cause: done}` (done check 1).

## Goal

The daemon holds runs (overview D1, D2, D3). Nothing about how a run executes changes: the daemon's child is `wf run` itself.

## Behavior

- **`wf run <wf> --background [--input k=v]... <request>`** (the flag anywhere before the request words): everything `wf run` checks before claiming (`lib/wf/cli.rb:199`–`:221`: the workflow loads and is trusted, it exists, its inputs are given) is checked here first, with the same messages. Then `Daemon::Client.request(op: "start", root: project.state_root, dir: @cwd, workflow:, inputs:, request:, env: @env.slice(*Daemon::ENV_KEYS))`, `Projects#note`, and:
  ```
  wf: r-c41a started in the daemon (example/notes, fix)
  wf: follow it with: wf show r-c41a@example/notes, or wf tui
  ```
  exit 0. No daemon: `wf: the daemon is not running; wf daemon start (or wf daemon install), or run without --background` exit 1. A refusal from the daemon: its error, exit 1.
- **`wf resume <run> --background`**: `Resume.target` and `Resume.prepare`'s checks, as `wf resume` and the TUI's `tui_resume` do (`lib/wf/cli.rb:412`), then `op: "resume"` with the target's root and dir; prints `wf: r-20d4 resumed in the daemon`. Works for `<run>@<project>` too.
- **`WF_DAEMON_RUN`**: when set, `CLI#run` claims exactly that id (`SequenceIds.new([id])`). Nothing else reads it.
- **`Daemon::Registry`** (D2): `put(entry)`, `update(key, pid:)`, `delete(key)`, `all`, `key(root, run)`; one JSON file per entry, written atomically (tmp + rename).
- **`Daemon::Spawner`**: `spawn(argv_tail, dir:, env:, log:)` → pid, as D1 says (`chdir`, `pgroup: true`, out and err appended to `logs/<key>.log`, the child env built from the daemon's env minus agent-only `WF_*` plus the request's subset plus `WF_STATE_DIR`). `Daemon::ENV_KEYS` lives here.
- **`ops/start.rb`**: picks an id (`RunIds`) unused in `root`, writes the registry entry, spawns `run <workflow> [--input k=v]... <request>` with `WF_DAEMON_RUN=<id>`, records the pid, then waits (polling the log every 0.1 s, 30 s at most) for `run.started`, answering `{ok: true, run, project}`; if the child exits first, deletes the entry and answers `{ok: false, error: <the child's last non-empty log line>}`.
- **`ops/resume.rb`**: the same for `resume <run>` (plus `--recover` when `recover: true`, used by 08), waiting for a `run.started` newer than the request.
- **Reaping** (server tick): `Process.wait2(-1, WNOHANG)` until none; for each exited child, its entry is deleted when the run's projection is not `:running` (ended; paused once 06 lands), kept otherwise (a crash: 08 recovers it). Entries whose pid is not the daemon's child (a daemon restarted while a detached child lived) are checked by `Store#live?` instead.
- **`status`**: `held` lists the registry, with each child's pid.
- **Test seam:** `test/fixtures/wf-daemon-child` is a Ruby script that requires wf and runs `Wf::CLI.start(ARGV, adapter: Wf::Adapters::Fake.new(<script from $WF_TEST_FAKE_SCRIPT>), clock: <a clock whose sleep is 10 ms>)`. The daemon in tests is built with `wf_argv: [RbConfig.ruby, <fixture>]`.

## Tests

- `test/daemon_background_test.rb`: a daemon in a thread with the fixture child; a temp repo whose workflow is a script step, then an owner step, then a script step:
  - `wf run fix --background "x"` returns within 5 s printing the run id; the registry has the entry; `wf daemon status` lists the run with the daemon's child pid;
  - the run's lock is held by the child (`Store#live?` true; the lock file names the child's pid, not the test's);
  - the owner answers through `Actions::Answer` (the TUI's path); the run ends `done`; the child exits; the entry is gone;
  - an untrusted workflow and a missing input are refused by `wf run --background` with `wf run`'s messages and no request sent;
  - no daemon: the refusal line, exit 1;
  - a child that fails before `run.started` (e.g. its worktree base doesn't resolve) is answered as an error naming the child's line, and leaves no entry;
  - a child killed with SIGKILL mid-script keeps its entry (the run is stale).
- `test/resume_cli_test.rb`: `wf resume <stale run> --background` sends `resume` with the run's recorded dir and root, and prints the line; a live run is refused before any request.
- `rake test` passes; AT-1 to AT-11 unchanged.

## Done when

`wf run fix --background "..."` returns at once with the run id, the daemon's child holds the run's lock, the owner's answer through the TUI's action is taken, the run ends `done` and leaves the registry, and `rake test` passes.

## Deployment

Not applicable: opt-in by a flag; without it, `wf run` is unchanged (No Go: `--background` isn't the default). Registry entries are removed as runs end; until 08, a crashed child's entry stays (harmless: status lists it as stale).
