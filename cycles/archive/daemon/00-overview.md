# Cycle: the wf daemon

Status: done (15 slices, all done; the real-machine reboot passed 2026-12-05, r-ebb8 for the hard reset; `rake e2e:reboot` passes all four checks; merged into master with cycle mvp-closeout 2026-12-07, archived). Written 2026-12-05. Roadmap cycle 3 (`pitches/daemon.md`, M). Built on branch `daemon`, one worktree per slice, test-first, a commit per step. No `wf run` of this repository's workflow: the cycle changes the runner a run of it depends on.

Baseline on `daemon` at 16842a7: `rake test` 828 runs, 4811 assertions, 0 failures, 0 errors, 0 skips (30.7 s).

## Goal

A run lasts as long as its work does. One daemon per user holds runs started with `--background`, carries on the runs it held after an unexpected shutdown, and stops cleanly for maintenance by pausing every live run on the machine at a step boundary. Runs in a terminal work as today.

What is already there, and what the daemon reuses unchanged:
- `wf resume` carries a stale run on from its log: replay, rerun an open script step, keep an open owner step or question, adopt an open agent tab or reopen it (`lib/wf/runner.rb:139`, `:192`, `:442`; `lib/wf/resume.rb:22`).
- A run is live while some process holds `runs/<run>/lock` (flock, `lib/wf/store.rb:181`, `:190`). The lock file holds `<pid> <run>` (`lib/wf/store.rb:315`). The inbox calls a running run whose lock nobody holds `stale` (`lib/wf/views/inbox.rb:39`, `lib/wf/views/run.rb:62`).
- `run.started` records `dir`, where wf was run (`lib/wf/runner.rb:113`), and `Resume.target` resumes from there (`lib/wf/resume.rb:41`).
- Every project root on the machine is noted under `$XDG_STATE_HOME/wf/projects/` (`lib/wf/projects.rb`), so one process can see every run.
- The TUI's `n` and Enter-then-`y` start `wf run` / `wf resume` in a herdr tab, with the env subset `Tui::StartRun::ENV_KEYS` (`lib/wf/tui/start_run.rb:17`).
- A script step runs in its own process group (`lib/wf/script_runner.rb:20`, `pgroup: true`).

What is missing: nothing holds a run but a terminal; nothing records a pause; nothing tells a terminal's runner to stop at a step boundary; the herdr adapter loses the restore race the spike found (`lib/wf/adapters/herdr.rb:198`: an adopted pane showing only its shell is "not alive"); `config.toml` has no sections (`lib/wf/config.rb:174`).

## Decisions

These are settled for the build. Every slice follows them; a slice that finds one wrong stops and asks rather than diverging. Record each in DECISIONS as it lands.

### D1. One runner: a child process per run

The daemon never runs a workflow itself. It holds a run by spawning `wf run` or `wf resume` as a child process, in the run's directory, and watching it. The child is the ordinary CLI: it claims or takes the run's lock exactly as a terminal does, writes the same log, and exits when the run ends or pauses. `Runner` and `Resume` keep one code path; the daemon adds only what to spawn and when.

- Spawned with `Process.spawn(env, *wf_argv, ..., chdir: dir, pgroup: true, out: log, err: log)`. `wf_argv` defaults to `[<bin_dir>/wf]` (`WF_BIN_DIR`, else the checkout's `exe/`, as `CLI#bin_dir`); it is injectable, so tests run a fixture (`test/fixtures/wf-daemon-child`, slice 05) that calls `Wf::CLI` with the fake adapter and a fast clock.
- The child's env: the daemon's own env, minus every agent-only `WF_*` variable (`WF_ROLE`, `WF_RUN`, `WF_STEP`, `WF_WORKTREE`, `WF_BASE`), plus the request's env subset (`Daemon::ENV_KEYS` = `Tui::StartRun::ENV_KEYS` + `HERDR_ENV HERDR_WORKSPACE_ID WF_BIN_DIR`), plus `WF_STATE_DIR=<root>`.
- A new run's id is picked by the daemon and handed to the child as `WF_DAEMON_RUN=<id>`; `CLI#run` claims exactly that id when it is set (one-id `SequenceIds`), so the daemon can answer with the id at once and write the registry entry before the child starts. A taken id makes the child fail before any event, and the daemon answers with its error.
- In-process threads were rejected: `Runner` reads `Process.pid`, `$stderr`, the cwd (`Resume` checks the cwd's repository) and blocks in `Open3.popen3`; a child gets all of that right for free, and a crash in one run can't take down the others.
- Under systemd every child is in the service's cgroup, so a daemon that dies takes its children with it (`KillMode=control-group`), and they are recovered on the next start. Started detached without systemd (D9), children may outlive a daemon crash; the daemon then finds their locks held and watches them until they free.

### D2. The daemon's own state: `$XDG_STATE_HOME/wf/daemon/`

`Daemon::Paths` (slice 01) is the only place these are spelled. `<d>` = `Project.state_home(env)/daemon` (`lib/wf/project.rb:27`), mode 0700.

| Path | What | Written by |
|---|---|---|
| `<d>/daemon.lock` | flock held by the daemon for its life: the daemon is running iff it is held (as a run's lock) | 01 |
| `<d>/daemon.json` | `{"pid", "version", "version_line", "started_at", "bin"}`, written atomically after the lock is taken | 01 |
| `<d>/daemon.sock` | the control channel (D3), mode 0600 | 01 |
| `<d>/daemon.log` | the daemon's own output when started detached (under systemd it goes to the journal) | 01 |
| `<d>/held/<key>.json` | one file per run the daemon holds (the registry): `{"run", "root", "dir", "project", "workflow", "env", "since", "pid", "log"}`; `<key>` = first 16 hex of sha256(root) + `-` + run, as `Projects#note` names roots | 05 |
| `<d>/logs/<key>.log` | the child's stdout and stderr (the runner's `wf: ...` lines), appended | 05 |
| `<d>/stop.json` | the stop request (D5) | 06 writes the reader; 09 writes it |

A registry entry is written before the child is spawned and removed when the child has exited and the run's projection is no longer `running` (ended or paused). An entry whose run is still `running` and not live (a crash, `--now`, a power loss) stays: it is what recovery reads (slice 08). An entry whose run some other process holds (a terminal `wf resume` took it over) is dropped.

### D3. The control channel: four JSON requests on a unix socket

One request per connection: the client writes one JSON object and a newline, the daemon answers with one JSON object and a newline and closes. Every answer has `"ok"`; a refusal is `{"ok": false, "error": "<one line for the owner>"}`. The daemon serves each connection in its own thread; the registry and the child table are under one Mutex. Results never come back this way: they are in the log, as the pitch says.

| Request | Answer | Slice |
|---|---|---|
| `{"op": "status"}` | `{"ok": true, "pid", "version", "started_at", "herdr": "up" \| "waiting" \| "unknown", "stopping": null \| {"id", "why"}, "held": [{"run", "root", "project", "dir", "pid", "since"}]}` | 01 (`herdr` is `"unknown"` until 08) |
| `{"op": "start", "root", "dir", "workflow", "inputs": {}, "request", "env": {}}` | `{"ok": true, "run", "project"}` once the child's log has `run.started`, or `{"ok": false, "error"}` with the last line the child wrote if it exits first (bounded by 30 s) | 05 |
| `{"op": "resume", "root", "dir", "run", "env": {}, "recover": false}` | `{"ok": true, "run"}` once a new `run.started{cause: resume}` is in the log, or the child's error | 05 (`recover` used by 08) |
| `{"op": "stop", "id", "why"}` | `{"ok": true, "held": <n>}`: from now on `start` and `resume` answer `{"ok": false, "error": "the daemon is stopping (<why>)"}`, and the daemon exits 0 once it has no child left | 09 |

`Daemon::Client` (01) speaks it; `Daemon::Client.running?(env)` is "the lock is held and the socket answers `status`". Ops are registered one file each under `lib/wf/daemon/ops/` (01 builds the table and `status`), so slices add ops without editing each other's files.

### D4. New log events (runner-authored; the only event changes of the cycle)

A run that is never paused or recovered writes exactly the events it writes today: AT-1 to AT-11 pass unchanged, and no existing event gets a new key.

| Event | Payload | Written by | When |
|---|---|---|---|
| `run.paused` | `{"by": "owner", "why": <string or null>, "stop": "<stop id>", "waiting": null \| "owner" \| "question"}` | the runner (06), under its lock | at a step boundary (`waiting: null`), or in place while the open step waits on the owner (`"owner"`: an owner step; `"question"`: an agent's open, unanswered question). The process then exits 75 with no `run.ended`. |
| `run.resumed` | `{"by": "owner", "paused_seq": <seq of the run.paused>}` | the runner (06), first event of `Runner#resume` on a paused run | before `run.started{cause: "resume"}` |
| `run.recovered` | `{"by": "daemon", "step": <open step or null>, "kind": "script" \| "agent" \| "owner" \| null, "rerun": <bool>, "last_event_at": <ts>}` | the runner (08), first event of a resume the daemon started after a crash | before `run.started{cause: "resume"}`; whether an agent tab was adopted or reopened is the following `session.opened{adopted}` |
| `run.not_resumed` | `{"by": "daemon", "cause": "recover" \| "restart", "reason": <one line>}` | the CLI child (`wf resume --recover`, 08) or `wf daemon restart` (11), holding the run's lock only to append it | when the daemon can't carry a run on; the run stays stale (recover) or paused (restart) |

`by: "owner"` names who asked; the event is the runner's and unsigned, as every runner event is (signing runner events is the next cycle's, a No Go here). `ts` is the when.

Projection (slice 02): `run.paused` sets `state :paused` and `s.paused = {at, by, why, stop, waiting, seq}`; `run.started` sets `:running` and clears `paused` and `not_resumed`; `run.resumed` and `run.recovered` change no state; `run.not_resumed` sets `s.not_resumed = {cause, reason, at}`. `running?` stays `state == :running`, so a paused run is never stale, and `wf done`, `wf ask`, `wf answer` refuse it as not live (the owner resumes it first).

Views (slice 02): the inbox gets a `paused` entry (`paused   <run>  <step>  2026-12-04 08:58 by the owner (maintenance); wf daemon resume <run>`, with `waiting on the owner` when `waiting` is set). A stale or paused entry with `not_resumed` adds `not resumed: <reason>`. `wf show` and `wf status` print `state: paused <when> by the owner (<why>)`. A live run held by the daemon is an ordinary live run: its child holds the lock, so nothing in the views changes for it.

### D5. Reaching every runner: a stop file each runner reads at step boundaries

`wf daemon stop` (and restart, and the TUI's stop) writes `<d>/stop.json`: `{"id": "s-<4 hex>", "why", "at", "by": "owner", "boot_id"}`. `boot_id` is `/proc/sys/kernel/random/boot_id` (empty when absent). `Daemon::StopFlag` (slice 06) reads it; a request whose `boot_id` is not this boot's is ignored, so a stop that was cut short never outlives a reboot. It is removed by `wf daemon start` and by `wf daemon restart` between its stop and its start (slice 10, 11). Ctrl-C on `wf daemon stop` leaves it, so runs still pause as their steps finish.

Every runner, terminal or daemon child, reads it through `Runner.new(stop_check:)`. The default is `nil` (never stops), so the runners tests build directly (`test/support/acceptance.rb:126`, `test/parallel_runs_test.rb:149`, `test/run_context_test.rb:111`, `test/step_commit_test.rb:52`, `test/git_worktree_test.rb:39`) never read the owner's state; `CLI#run` and `CLI#resume` (`lib/wf/cli.rb:225`, `:254`) pass `Daemon::StopFlag.new(@env)`, and a daemon child is a CLI:
- **Nothing new starts.** `Runner#start` and `Runner#resume` raise `Runner::Error, "wf: wf is stopping (<why>); nothing new starts until wf daemon start"` before any event. This also covers the daemon's children, so the daemon needs no check of its own beyond D3's `stop`.
- **At the step boundary.** `Runner#perform_live`, before `cap!` and `enter`: a set flag raises `Runner::Pause` (an `Exception`, like `Halt`), and `conclude` appends `run.paused{waiting: null}` and returns 75. `enter(DONE)` is not a boundary: a run whose last step finished ends `done`.
- **A step that can't finish without the owner pauses where it is.** `Executors::Human#call`'s poll loop raises `Pause(waiting: "owner")`; `Executors::Agent#watch_turn` raises `Pause(waiting: "question")` while this step's agent has an open, unanswered question. The turn stays open; `wf resume` already waits on it again with no new prompt (`lib/wf/executors/human.rb:83`).
- A signal was rejected: it can't reach a runner blocked in a script's `t.join` without interrupting the step, and a file says why and survives the stopper.

`Resume.prepare` accepts a `:paused` run as well as a stale one (`lib/wf/resume.rb:28`). Replaying a boundary pause answers every recorded step from the log and goes live at the next `step` call (`perform_open` finds the accepted report, `lib/wf/runner.rb:197`).

### D6. `--now` and the timeout: kill as a crash would

`Daemon::Kill.run(store, run)` (slice 09) reads the runner's pid from the run's lock file, sends SIGTERM to the process group of each child of that pid that leads its own group (a script step: `/proc/<pid>/task/*/children`), SIGKILLs the runner at once, and SIGKILLs those groups after 5 s. The runner writes nothing: no `run.ended`, no `script.ended`. The run is stale; a script step is rerun on resume; an agent mid-turn keeps working in herdr and is adopted on resume. A daemon child killed this way keeps its registry entry, so the daemon's next start recovers it (done check 4). A terminal run killed this way is left stale for the owner (`wf resume --background <run>`): the daemon recovers only runs it held (No Go). The stop says which runs it cut, by name.

### D7. herdr readiness lives in the adapter

`Adapter#await_agent(handle, command:, grace:)` returns `:back` or `:lost`; the default is `alive?(handle) ? :back : :lost` (slice 04). `Adapters::Herdr`:
- a tab missing from herdr (`tab_exists?` false) is `:lost` at once: the daemon has already waited for herdr's server (below), and the spike found tabs restored with their ids within 0.2 s of boot, so a missing tab is the save-lag case;
- otherwise it polls `herdr pane process-info --pane <id>` until one of `foreground_processes[].name` is the agent the log launched, then `:back`; `pane_not_found`, or no match after `grace`, is `:lost`. The agent's name is the basename of the first word of the recorded `session.opened.command` that is not `env`, `exec` or a `VAR=value`; when there is none, or the command is more than one shell command, any foreground other than the shell counts (today's rule). `herdr pane process-info` reports `foreground_processes` with `name` and `argv` (checked against herdr 0.9.5);
- `agent_status` is not read until the pane is back;
- `Adapter::RESTORE_GRACE = 15` seconds (the spike's slowest agent was ready at about 5 s), with the sleep injectable.

`Runner#adopt_session` (`lib/wf/runner.rb:442`) calls `await_agent` instead of `tab_exists?` + `alive?`, for every resume, so a hand `wf resume` straight after a reboot gets it too.

The daemon (slice 08) waits, before it spawns any recovery, until `Adapters::Herdr#server_up?` (`herdr status --json`, `server.running`) is true, polling each second with no limit; `status` answers `"herdr": "waiting"` meanwhile and `"up"` after. A machine without herdr (`herdr` not found) answers `"unknown"` and recovers anyway; such runs fail at bind and are recorded `run.not_resumed`.

### D8. Config: `[daemon] stop_timeout`

`Config` (slice 03) learns `[section]` headers. Known keys are per section: top level `workflow_repos`; `[daemon]` `stop_timeout`. Unknown sections and keys are refused by line, as today. `stop_timeout = "none"` (the default) or a duration: `"<n>s"`, `"<n>m"`, `"<n>h"`. `Config#daemon_stop_timeout` returns seconds or nil; `Config.duration(text)` is the one parser, also used for `wf daemon stop --timeout`.

### D9. The service: a systemd user unit with linger, and nothing else

`Daemon::Systemd` (01 creates it with `installed?`, `start`; 07 adds `install!`, `uninstall!` and the unit text) runs every command through an injectable `run: ->(*argv) { [out, err, status] }`; tests pass a recorder and never touch systemd. The unit is `$XDG_CONFIG_HOME/systemd/user/wf-daemon.service`:

```ini
[Unit]
Description=wf daemon: holds wf runs
After=herdr.service

[Service]
Type=simple
ExecStart=<bin_dir>/wf daemon run
Restart=on-failure
RestartSec=2
KillMode=control-group
Environment=PATH=<the installer's PATH>

[Install]
WantedBy=default.target
```

- `After=herdr.service` orders start after herdr and stop before it; no `Wants=`/`Requires=`: wf doesn't manage herdr (No Go). If there is no such unit, it is ignored.
- `<bin_dir>` is the installed shim's directory, which `wf self-update` rewrites in place, so a restart runs the new version. `PATH` is captured so the children's agents and herdr are found; `wf daemon install` again refreshes it.
- install: write the unit, `systemctl --user daemon-reload`, `systemctl --user enable --now wf-daemon.service`, and `loginctl enable-linger` unless `loginctl show-user <user> --property=Linger` says `yes`; then wait for `status` and print `wf: the daemon starts at boot and is running (wf <v>, pid <n>)`. It refuses without `systemctl` on PATH.
- uninstall refuses while the daemon holds a live run (`wf daemon stop first`), else `disable --now`, removes the unit, `daemon-reload`, and says linger was left on.
- SIGTERM to the daemon (a shutdown or `systemctl --user stop` without `wf daemon stop`) is an unexpected stop: the daemon exits at once, systemd stops its children, and the next start recovers them. Only `wf daemon stop` is graceful.

### D10. The `wf daemon` command

`CLI#call` gets one line, `when "daemon" then Daemon::Command.new(...).call(args)` (01), and USAGE gets the whole `wf daemon` block at once (01). `Daemon::Command` dispatches each subcommand to `Daemon::Commands::<Name>` in `lib/wf/daemon/commands/<name>.rb`; a name whose file is not there yet says `wf daemon <name>: not built yet`. So slices add files, not branches in a shared method.

| Command | What | Slice |
|---|---|---|
| `wf daemon run` | the daemon in the foreground: what systemd's `ExecStart` runs, and what tests run | 01 |
| `wf daemon start` | `systemctl --user start` when the unit is installed, else `wf daemon run` spawned detached (`pgroup`, output to `daemon.log`); waits for `status`. 10 adds: clears the stop flag; says how many runs are paused | 01, 10 |
| `wf daemon status` | the pitch's block: daemon line (version; a mismatch note from 11), herdr line, every live run on the machine (daemon-held or `in a terminal`) and every paused one | 01 |
| `wf run --background`, `wf resume <run> --background` | hand the run to the daemon | 05 |
| `wf daemon stop [--why <text>] [--timeout <dur>] [--now]` | D5, D6 | 09 |
| `wf daemon resume <run> \| --all` | resume paused runs in the daemon | 10 |
| `wf daemon restart [--why <text>]` | stop, start, resume what this stop paused | 11 |
| `wf daemon install`, `wf daemon uninstall` | D9 | 07 |

Every `wf daemon` command works outside any project: it reads every noted root through `Stores.machine(env:, clock:)` (01; every run qualified `<run>@<project>`), never `Project.resolve`.

A run line, everywhere the daemon lists runs (status, stop's progress, restart): `Views::Daemon.run_line` (01), a pure function of the projection: `<run>@<project>  <workflow>  <step>  agent turn (<role>) | script (<command>) <age> | waiting on the owner | paused <when> by the owner (<why>)`.

### D11. The TUI

All in two slices, in order, since both touch `lib/wf/tui/app.rb`, `frame.rb` and `CLI#tui`:
- 12: `n` and Enter-then-`y` resume go through `Daemon::Client` when the daemon is running (notice: `r-c41a started in the daemon`), else a herdr tab as today.
- 13: paused runs in the inbox (02 already renders them) take Enter, then `y`, to resume in the daemon; `S` in the inbox asks `stop: pause every run? why:` and starts a stop without waiting (writes the flag, sends `stop`); the top line says `stopping (<why>): <n> to pause` while a stop is under way, and `daemon wf <v>: wf daemon restart` when the daemon runs another version than the TUI.

### D12. Exit codes and lines

`wf run` / `wf resume` in a terminal exit 75 when the run paused, printing `wf: run <run> paused (<why>); wf daemon resume <run>`. `wf daemon stop` exits 0 when every run paused or ended, 1 when it had to kill (timeout, `--now`) or was interrupted.

## How the cycle runs

- One agent per slice, each in its own worktree branched from `daemon` after its dependencies merged, test-first, a commit per step; merge back into `daemon` when `rake test` passes. Set the slice's `Status:` line when it is done.
- The AT rule: AT-1 to AT-11 pass unchanged; a run that is never paused or recovered writes exactly today's events (D4).
- The projection stays a pure fold and the views stay pure (`lib/wf/views/`, `lib/wf/tui/app.rb`, `frame.rb`); IO lives in `lib/wf/daemon/` and the CLI.
- Every test that runs a daemon or a runner points `XDG_STATE_HOME` (and the stop flag) at a temp dir. No test touches systemd, loginctl, the real herdr or the owner's state.
- Record small choices in DECISIONS under "cycle daemon NN".

## Slices

| # | Slice | Delivers | Depends on | Size | Files touched |
|---|---|---|---|---|---|
| 01 | [the daemon answers status](01-the-daemon-answers-status.md) (done) | `wf daemon run/start/status`, daemon lock/json/socket, `Daemon::Client`, op table, `Stores.machine`, `Views::Daemon.run_line`, `Daemon::Systemd#installed?/start` | none | M ~170 | new `lib/wf/daemon.rb`, `lib/wf/daemon/{paths,server,client,command,systemd}.rb`, `lib/wf/daemon/ops/status.rb`, `lib/wf/daemon/commands/{run,start,status}.rb`, `lib/wf/views/daemon.rb`; `lib/wf/cli.rb` (1 dispatch line + USAGE), `lib/wf/stores.rb` (`.machine`), `lib/wf.rb` (requires) |
| 02 | [paused runs show in the inbox](02-paused-runs-show-in-the-inbox.md) (done) | the four D4 events in the projection; paused entries and `not resumed:` in `wf inbox`, `wf show`, `wf status`, the TUI's lists | none | S ~110 | `lib/wf/projection.rb`, `lib/wf/views/{inbox,run,runs}.rb`, `lib/wf/tui/frame.rb` (entry lines only) |
| 03 | [config reads a daemon section](03-config-reads-a-daemon-section.md) (done) | `[daemon] stop_timeout`, `Config.duration` | none | S ~50 | `lib/wf/config.rb` |
| 04 | [a resume waits for a restored agent](04-a-resume-waits-for-a-restored-agent.md) (done) | `Adapter#await_agent`, herdr's foreground-name check with grace, `Herdr#server_up?`, `adopt_session` uses it | none | S ~70 | `lib/wf/adapter.rb`, `lib/wf/adapters/{herdr,fake}.rb`, `lib/wf/runner.rb` (`adopt_session` only) |
| 05 | [a run starts in the background](05-a-run-starts-in-the-background.md) (done) | `wf run --background`, `wf resume --background`, `start`/`resume` ops, the registry, child spawning and reaping | 01 | M ~190 | new `lib/wf/daemon/{registry,spawner}.rb`, `lib/wf/daemon/ops/{start,resume}.rb`, `test/fixtures/wf-daemon-child`; `lib/wf/daemon/server.rb` (reap tick), `lib/wf/cli.rb` (`run`, `resume`: the flag and `WF_DAEMON_RUN`) |
| 06 | [a run pauses at a step boundary](06-a-run-pauses-at-a-step-boundary.md) (done) | `Daemon::StopFlag`, `Runner::Pause`, `run.paused` / `run.resumed`, rc 75, nothing new starts, `Resume.prepare` takes paused runs | 02 | M ~150 | new `lib/wf/daemon/stop_flag.rb`; `lib/wf/runner.rb` (`start`, `resume`, `perform_live`, `conclude`), `lib/wf/executors/{human,agent}.rb` (wait loops), `lib/wf/resume.rb` (`prepare`), `lib/wf/cli.rb` (the two `Runner.new` calls pass `stop_check:`) |
| 07 | [the daemon installs as a user service](07-the-daemon-installs-as-a-user-service.md) (done) | `wf daemon install/uninstall`, the unit, linger | 01 | M ~130 | `lib/wf/daemon/systemd.rb` (install/uninstall/unit), new `lib/wf/daemon/commands/{install,uninstall}.rb` |
| 08 | [the daemon recovers its runs](08-the-daemon-recovers-its-runs.md) (done) | recovery at start: herdr wait, `wf resume --recover`, `run.recovered`, `run.not_resumed` | 01, 02, 04, 05 | M ~170 | new `lib/wf/daemon/recovery.rb`; `lib/wf/daemon.rb` (boot calls recovery), `lib/wf/daemon/ops/status.rb` (herdr field), `lib/wf/cli.rb` (`resume --recover`), `lib/wf/runner.rb` (`resume(recover:)`) |
| 09 | [daemon stop pauses every run](09-daemon-stop-pauses-every-run.md) (done) | `wf daemon stop --why --timeout --now`, the `stop` op, `Daemon::Kill`, progress lines | 01, 03, 06 | M ~190 | new `lib/wf/daemon/commands/stop.rb`, `lib/wf/daemon/{kill,stopping}.rb`, `lib/wf/daemon/ops/stop.rb`; `lib/wf/daemon/server.rb` (exit when stopping and childless) |
| 10 | [paused runs resume in the daemon](10-paused-runs-resume-in-the-daemon.md) (done) | `wf daemon resume <run> \| --all`; `start` clears the stop flag and counts paused runs | 05, 06 | S ~90 | new `lib/wf/daemon/commands/resume.rb`; `lib/wf/daemon/commands/start.rb` |
| 11 | [the daemon restarts onto a new version](11-the-daemon-restarts-onto-a-new-version.md) (done) | `wf daemon restart`, version mismatch in status, a run the new wf can't carry stays paused with `run.not_resumed` | 09, 10 | S ~110 | new `lib/wf/daemon/commands/restart.rb`; `lib/wf/daemon/commands/status.rb` (mismatch note) |
| 12 | [the TUI starts and resumes through the daemon](12-the-tui-starts-and-resumes-through-the-daemon.md) (done) | `n` and stale Enter-`y` via the daemon when it runs | 05 | S ~60 | `lib/wf/cli.rb` (`tui`, `tui_resume`), `lib/wf/tui/start_run.rb`, `lib/wf/tui.rb` (notice text) |
| 13 | [the TUI pauses, resumes and stops](13-the-tui-pauses-resumes-and-stops.md) (done) | paused Enter-`y`, `S` stop, stopping and version notes on the top line | 09, 10, 12 | M ~150 | `lib/wf/tui/{app,frame,buttons}.rb`, `lib/wf/tui.rb`, `lib/wf/cli.rb` (`tui`) |
| 14 | [reboots in the simulation](14-reboots-in-the-simulation.md) (done) | the reboot simulation as a repeatable e2e: power cycle, planned reboot, stop timeout, with real agents | 07, 08, 09, 10 | M | `spikes/reboot-sim/` → `e2e/reboot-sim/` (moved), new `e2e/reboot-sim/{checks,workflow.rb,...}`, `Rakefile` (`rake e2e:reboot`, not in `rake test`) |
| 15 | [a real machine reboot](15-a-real-machine-reboot.md) (done) | the owner's checklist and its result | 14, 11, 13 | owner | `cycles/archive/daemon/15-a-real-machine-reboot.md` only |

Sizes are non-test LOC, bottom-up × 1.5 (see Calibration).

### Waves (what can run at once)

| Wave | Slices, in parallel | Why they don't collide |
|---|---|---|
| 0 | 01, 02, 03, 04 | disjoint files: 01 is new files under `lib/wf/daemon/` plus one line in `cli.rb` and `stores.rb`; 02 the projection and views; 03 `config.rb`; 04 the adapters and `Runner#adopt_session` |
| 1 | 05, 06, 07 | 05: `cli.rb#run/#resume`, new daemon files, `server.rb`; 06: `runner.rb` (not `adopt_session`), executors, `resume.rb`, `cli.rb` (Runner construction lines only); 07: `systemd.rb`, new command files. 05 and 06 both touch `cli.rb#run` and `#resume` (05 the argument parsing and the daemon branch, 06 one keyword on each `Runner.new`): the second to merge rebases, expected to be trivial |
| 2 | 08, 09, 10, 12 | 08: `recovery.rb`, `daemon.rb#boot`, `cli.rb#resume`, `runner.rb#resume`; 09: new stop files, `server.rb` loop; 10: new `commands/resume.rb`, `commands/start.rb`; 12: `cli.rb#tui*`, `tui/start_run.rb`, `tui.rb`. Known touch points: 08 and 12 both in `cli.rb` (different methods); 08 and 09 both near `server.rb`/`daemon.rb` (08 in boot, 09 in the loop) |
| 3 | 11, 13 | 11: new `restart.rb`, `commands/status.rb`; 13: TUI files |
| 4 | 14 | needs the whole daemon |
| 5 | 15 | the owner's |

The critical path is 01 → 05 → 08 → 14 → 15. Line A (background, recovery) is 05 → 08 (+ 12); line B (pause, stop, resume, restart) is 06 → 09 → 10 → 11 (+ 13); line C (install) is 07 alone.

## Done check (pitch) → slices

| # | Check | Delivered by | Proven where |
|---|---|---|---|
| 1 | `--background` returns at once and delivers, the owner answering from the TUI, no terminal open | 05 (+ 12 for the TUI's `n`) | 05's test: the daemon in a thread, a real child process, the owner's answer through `Actions::Answer` (the TUI's path) |
| 2 | after a power cycle the daemon comes back at boot and carries on an agent-turn run (same herdr session) and a script-step run (rerun); both deliver | 04, 07, 08 | 08's tests (recovery spawns, `run.recovered`, adoption via the fake adapter); 14 in the simulation with real agents |
| 3 | `wf daemon stop` before a planned reboot waits for a script step and an agent turn, pauses every run including a terminal one, survives the reboot paused; `wf daemon resume --all` carries each on from the step after its pause | 06, 09, 10 | 06, 09, 10's tests; 14 in the simulation |
| 4 | `wf daemon stop --timeout 1m` against a longer step stops it; the next start recovers it | 03, 08, 09 | 09's test (kill, registry entry kept) + 08's (recovered); 14 in the simulation |
| 5 | `wf daemon restart` after `wf self-update` puts the daemon on the new version and resumes what it paused | 11 | 11's tests (two fake installs); the owner's checklist in 15 |
| 6 | checks 2 to 4 pass in the reboot simulation as a repeatable e2e with real agents | 14 | `rake e2e:reboot` |
| 7 | one real machine reboot: a run mid-agent-turn survives and delivers | 15 | the owner, over SSH |

## Prerequisites

| Prerequisite | Needed by | Delivered by | Status |
|---|---|---|---|
| unix sockets, `Process.spawn`, flock (Ruby stdlib) | 01, 05 | none | present |
| `/proc/<pid>/task/*/children`, `/proc/sys/kernel/random/boot_id` (Linux) | 06, 09 | none | present on Linux; the pitch supports Linux only. Absent: boot id is empty (always matches), kill falls back to the runner alone |
| herdr's `pane process-info` `foreground_processes[].name` | 04 | none | present in herdr 0.9.5 (checked 2026-12-05) |
| `systemctl --user`, `loginctl` | 07 (real use only) | none | the owner's machines; tests inject a recorder |
| podman, systemd in a container | 14 | the spike's image | present (`spikes/reboot-sim/`, SPIKES.md "Reboot simulation") |
| `[daemon] stop_timeout` config key | 09 | 03 | done (03) |

No new gems.

## Calibration

Departure from `draft-slices`: there are no PRs to calibrate against. Work lands on `master` by `bin/deliver` or by merging a cycle branch (`git log --merges`: only cycle-branch merges), as the resume and decoupling cycles recorded. The last 11 commits touching `lib/` (9abafa2 … 89a9459) are one job each, 2 to 148 lines changed in `lib/`, median 45, p75 85: one slice here is two to four such commits. So `team norm: not established`; sizes are bottom-up × 1.5 and given as S (≤ 100) or M (≤ 200). Recompute after 01–04 land and re-estimate 08–13 if they ran over.

## Risks

| Risk | Affects | Mitigation |
|---|---|---|
| A unix socket path is limited to 107 bytes; a long `XDG_STATE_HOME` (a deep temp dir in tests) can exceed it | 01 | `Daemon::Paths` refuses with a message naming the path; tests use a short `Dir.mktmpdir` prefix |
| Tests that read the real `$XDG_STATE_HOME` would see the owner's stop flag or daemon | 06, every CLI test | `Runner`'s `stop_check:` defaults to none; CLI tests already pass their own env, and 06 checks that each sets `XDG_STATE_HOME` to a temp dir |
| A child's herdr workspace: outside a herdr pane the adapter picks the workspace whose repo root is the run's (`lib/wf/adapters/herdr.rb:253`) | 05, 08 | the request carries `HERDR_ENV`/`HERDR_WORKSPACE_ID` when the caller is in a pane, and the registry keeps them for recovery; herdr restores workspace ids (spike) |
| Paused owner steps can't be answered until resumed | 02, 06 | the inbox entry says `waiting on the owner; wf daemon resume <run>`; owner question 2 |
| `run.paused` says `by: "owner"` but is unsigned | 06 | as every runner event today; signing runner events is the next cycle's |
| Children of a detached (non-systemd) daemon outlive it | 05, 08 | recovery skips runs whose lock is held and keeps watching them |
| A permission mode dropped by herdr's restore makes a recovered claude ask before acting (spike) | 08, 14 | as the pitch says: herdr reports it blocked and the run waits for the owner; 14 launches its agents with settings that don't depend on the flag |
| The real reboot differs from the simulation (network timing, `/tmp`, other agents) | 15 | the owner's checklist |

## Questions for the owner (defaults chosen; the build goes on unless you change them)

1. **SIGTERM to the daemon without `wf daemon stop` is treated as a crash** (a shutdown, `systemctl --user stop`): children are killed and recovered at the next start. The alternative, a graceful stop on SIGTERM, would make every unplanned shutdown wait on running steps, which systemd's stop timeout cuts anyway. Default: crash.
2. **A paused run can't be answered until it is resumed** (`wf answer` refuses it as not live). Allowing it would mean a runner-less write path for owner answers, which the run-lifecycle cycle ruled out. Default: refuse, and the inbox says how to resume.
3. **What "a workflow the new wf can't run" means for restart (11):** its bound source fails to load under the new wf (pinned to a newer wf, or a DSL error), or its `wf_version` pin is behind migration steps (`Migrate.behind?`). Such a run stays paused with `run.not_resumed{cause: "restart"}`. Default: both.

## Slice audit

- **Minimal:** every slice traces to a pitch section and a done check (table above). Left out as not asked for: pausing or cancelling one run (No Go), recovering runs the daemon didn't hold (No Go), launchd (No Go), restoring the launch flags herdr drops and managing herdr's unit (Rabbit Holes), signing the new events (next cycle).
- **Sufficient:** each slice names every file it changes and the decisions it builds on. Call sites changed: `Runner.new` gets `stop_check:` only from `CLI#run` and `CLI#resume` (06; the five test constructors keep the nil default); `Runner#adopt_session`'s only caller is `session_for` (04); `Resume.prepare` is called from `CLI#resume`, `CLI#tui_resume` (both unchanged by its new acceptance of paused runs, 06) and newly from 05, 10, 11; `Config.load` callers are unaffected by sections (03).
- **No duplication:** the run line (01) is reused by status, stop and restart; the stop is split `begin`/`wait` (09) so the TUI reuses it; recovery is the `resume` op with a flag (05, 08); restart is stop + start + resume (09, 10).
- **Right-sized:** every `lib/` slice is ≤ ~190 LOC by estimate. 01 was kept to the skeleton by moving the registry to its first writer (05) and the herdr line's content to 08. The TUI is two slices because 12 is useful as soon as 05 lands, while 13 needs 09 and 10.
- **Floor:** 03 (config) is small but separately droppable and in a different file from its user (09), which lets it run in wave 0; 02 is read-only but shows the owner something real (a hand-written or 06-written pause) and takes the projection out of three later slices' way.

## Departures from the draft-slices procedure

- **Layout:** `cycles/daemon/` (now `cycles/archive/daemon/`), not `slices/daemon/`: this repository's cycles live under `cycles/` and `bin/cycle` reads that layout (`cycles/archive/resume/00-overview.md` recorded the same departure). Slice files follow the repository's format (Status line, Goal, Behavior, Tests, Done when) with the skill's Job, size, axis, dependencies and Deployment added; `bin/cycle pick` reads the `Status:` lines.
- **Parallel waves:** the skill sequences slices strictly; the developer asked for parallel lines of work. Waves are listed with each slice's files so the orchestrator can run disjoint slices in separate worktrees; where two slices in a wave touch one file, the overview names the methods each touches.
- **No product review:** there is no `pitches/.reviews/daemon.md`. The pitch is roadmap cycle 3, shaped with the owner (the reboot spike and the owner's own herdr check are recorded in it), and planning was asked for by the developer. That is recorded here as an exception, not as a passing review or an approved bet.
- **Calibration:** no PRs (above); sizes are bottom-up × 1.5.
