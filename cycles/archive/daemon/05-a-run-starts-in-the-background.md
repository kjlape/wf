# 05: a run starts in the background

Status: done.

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

## Decisions (made while building)

- **Reaping waits by pid, not `wait2(-1)`.** The daemon waits only for the pids it spawned (`Process.wait2(pid, WNOHANG)` for each), because a wait for any child would take ones other threads wait for: `Open3` (git, called from the ops' threads) and, in tests, the test process's own children.
- **`Daemon::Children`** (new `lib/wf/daemon/children.rb`, outside the slice's file list) holds the registry, the pid table and their one Mutex, and the shared `launch` (put the entry, spawn, record the pid, wait for a new `run.started`) and `reap`; `Daemon#children` exposes it to the ops and to `Server#tick`. Kept out of `daemon.rb` and `server.rb`, which 08 and 09 also edit.
- **Settling an entry (D2):** a child that exited leaves its entry when the run is no longer `running` (ended, or paused once 06 lands) or some other process holds its lock; a `running` run nobody holds keeps it (08 recovers it). An entry whose pid is not this daemon's child (an earlier daemon's) is checked each tick by `Store#live?`: kept while its lock file names that pid, dropped when another process holds the run or the run is no longer running. An unreadable log keeps the entry.
- **A launch whose child exits before `run.started`** puts the registry back as it was: no entry for a start, and for a resume the entry from before (a crashed run's stays for recovery). The answer is the child's last non-empty log line (follow-up: of this child's own output, read from the log's size at the spawn, since a resume's log holds earlier children's too; `usage:` lines are passed over, so a missing input is answered with `wf: workflow :<wf> needs --input <name>=<value>` rather than `wf run`'s usage line). After 30 s without `run.started` the answer is `wf: run <run> did not start within 30 s; see <log>`; the child and its entry are left alone.
- **`resume` refuses a run whose entry's pid is still the daemon's child** (`wf: run <run> is already held by the daemon (pid <n>)`) before spawning; any other refusal is the child's own (`wf resume`'s checks run again in the child).
- **Addendum (follow-up): two resumes of one run at once.** The child check ran outside the Mutex, so two `resume` requests for the same run (the TUI's `y` on a stale run while `wf daemon resume --all` or recovery resumes it) could both spawn; the loser's child refused on the run's lock, and its reap and refusal clean-up deleted the winner's entry, so status no longer listed the run and a daemon crash would not recover it. `Children#launch` now checks and spawns under the one Mutex: a key a launch is still under way for is refused with `wf: run <run> is already being resumed by the daemon`, a key a child of the daemon holds with the `already held` line above, both before anything is written or spawned (and without `"refused"`, so recovery keeps the entry). Its refusal clean-up puts back the previous entry (`keep_previous: true`, the resume op) or deletes it only while the entry there is still the one it wrote (its pid), and reaping settles an exited child's entry only while it names that child. Test: `test_a_second_resume_of_a_run_in_flight_is_refused_and_leaves_the_first_ones_entry` (an injected spawner, `Children.new(daemon, spawner:)`).
- **`Spawner#spawn(argv_tail, dir:, env:, root:, log:)`** takes `root` for `WF_STATE_DIR`. The child's env is exactly the computed one (`unsetenv_others`); `WF_DAEMON_RUN` is dropped from the daemon's own env with the agent-only variables. stdin is `/dev/null`; out and err go to `logs/<key>.log` (0600), appended.
- **The project name** in the registry and the `start` answer is `Project.resolve(cwd: dir, env: <the child's env>).name`, else the directory's basename; the request carries no name.
- **`WF_DAEMON_RUN`:** a taken id fails the child with `wf: run id <id> is already taken` (a `Store::Error`, exit 1) rather than `SequenceIds`' bare exhaustion error.
- **Output:** both `wf run --background` lines go to stdout (the run id is the command's result); refusals go to stderr. `wf resume <run>@<project> --background` prints the name as given. A `Client::Down` other than "not running" (the daemon held its lock but did not answer) prints its own message.
- **`--background` for `wf run`** is read anywhere among the leading `--input` flags; after the first request word it is part of the request. For `wf resume` it may come before or after the run. USAGE shows both.
- **`wf daemon status`** is unchanged: it lists a held run without `in a terminal`; the pid is in the `status` op's `held` entries (`{run, root, project, dir, pid, since}`), which the test checks.
- **Tests:** `test/daemon_registry_test.rb` (registry, child env, spawn) is new besides the two the slice names. The resume CLI tests use a stand-in daemon (a held lock and a socket that records requests); `daemon_background_test.rb` also resumes a SIGKILLed background run through the daemon to `done`.
- **Addendum (code review): `WF_DAEMON_RUN` stops at the run that claims it.** The child's whole env carries it, and scripts and agents inherit the child's env, so a script step's nested `wf run` claimed the parent's id and failed as taken. `Runner#script_env` and `agent_env` now unset it (`nil`), as `script_env` already does `WF_ROLE`; the runner stays pure and ENV is untouched.

## Deployment

Not applicable: opt-in by a flag; without it, `wf run` is unchanged (No Go: `--background` isn't the default). Registry entries are removed as runs end; until 08, a crashed child's entry stays (harmless: status lists it as stale).
