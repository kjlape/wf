# 01: the daemon answers status

Status: done (2026-12-05). Choices made while building are in DECISIONS, "Cycle daemon" (its slice 01 part): notably `run_line` also takes the run's events (`run_line(run, state, events, now:, held:)`), and the status block's daemon line names the pid.

- **Depends on:** none. **Parallel with:** 02, 03, 04 (wave 0).
- **Size:** M, est ~170 LOC (bottom-up ~115 × 1.5; analogue: none, team norm not established). **Axis:** none (walking skeleton).
- **Files:** new `lib/wf/daemon.rb`, `lib/wf/daemon/{paths,server,client,command,systemd}.rb`, `lib/wf/daemon/ops/status.rb`, `lib/wf/daemon/commands/{run,start,status}.rb`, `lib/wf/views/daemon.rb`; `lib/wf/cli.rb` (one `when "daemon"` line and the USAGE block), `lib/wf/stores.rb` (`Stores.machine`), `lib/wf.rb` (requires).

**Job:** When the owner (or systemd) starts the daemon, the owner can see it running, its version, and every live and paused run on the machine, observed via `wf daemon status`.

## Goal

The thinnest daemon that is really there: one per user, found by its lock, answering one request on its socket, and the commands that start it and ask it. Every later slice adds an op file, a command file, or a hook in its boot, and never re-plans these paths (overview D2, D3, D10).

## Behavior

- **`Daemon::Paths`** (D2): `dir`, `lock`, `json`, `socket`, `log`, `held_dir`, `logs_dir`, `stop` from `Project.state_home(env)`. Creates `dir` 0700. Refuses a socket path over 107 bytes, naming it.
- **`Wf::Daemon`** (`lib/wf/daemon.rb`): `#run` takes `daemon.lock` (flock, non-blocking: a second daemon exits 1, `wf: the daemon is already running (pid <n>)`), writes `daemon.json` atomically (`pid`, `version`, `version_line`, `started_at`, `bin`), binds `daemon.sock` (0600, a stale socket file removed first), then `#boot` and the serve loop. `#boot` is a method with nothing in it yet but a comment naming what 08 adds; keep it a list of calls so slices add lines. SIGTERM and SIGINT end the loop; on the way out it removes the socket and `daemon.json` and releases the lock. Injectable: `env`, `clock`, `out`, `wf_argv` (D1; unused until 05).
- **`Daemon::Server`**: accepts on the socket (`IO.select` with a 1 s tick, so later slices can add per-tick work: 05 reaps there), one thread per connection, reads one JSON line, dispatches `op` through `Daemon::Server::OPS` (a Hash registered by `lib/wf/daemon/ops/*.rb`), writes one JSON line. Unknown op: `{"ok": false, "error": "unknown op <op>"}`; bad JSON likewise.
- **`ops/status.rb`**: D3's answer. `held` is `[]` until 05 adds the registry; `herdr` is `"unknown"` until 08; `stopping` is `null` until 09.
- **`Daemon::Client`**: `.running?(env)` (lock held and `status` answers within 2 s), `.request(env, hash)` (raises `Daemon::Client::Down` when there is no daemon).
- **`Daemon::Command`** (D10): `wf daemon <name> ...` → `Daemon::Commands::<Name>`; a missing file says `wf daemon <name>: not built yet` (exit 64). No subcommand prints the usage block.
- **`wf daemon run`**: `Daemon.new(...).run` in the foreground; exit 0 on SIGTERM.
- **`wf daemon start`**: when `Daemon::Systemd#installed?` (the unit file exists, D9), `systemctl --user start wf-daemon.service`; else `wf daemon run` spawned detached (`pgroup: true`, stdout/stderr to `daemon.log`, `Process.detach`). Either way it waits up to 10 s for `status` and prints `wf: the daemon is running (wf <v>, pid <n>)`; already running: says so, exit 0. `Daemon::Systemd` here has `UNIT`, `unit_path`, `installed?`, `start`, all through the injectable `run:`.
- **`wf daemon status`**: not running → `daemon    not running (wf daemon start; wf daemon install to start it at boot)`, exit 3 (as `systemctl is-active` does). Running → the pitch's block:
  ```
  daemon    running since 09:12 (wf 0.4.0)
  herdr     unknown
  runs      1 live, 1 paused
    r-7a2e@acme/storefront   feedback   build_1   agent turn (dev)   in a terminal
    r-5be1@example/notes     fix        paused 2026-12-04 08:58 by the owner (maintenance)
  ```
  Runs come from `Stores.machine` (every live run, `in a terminal` unless the daemon's `held` lists it; every run whose state is `:paused`, which shows nothing until 02 lands).
- **`Stores.machine(env:, clock:)`**: a `Stores` over every noted root (`Projects#all`) with no home root, so every run id is `<run>@<project>`. Every `wf daemon` command uses it, never `Project.resolve`: it works outside any repository.
- **`Views::Daemon.run_line(run, state, now:, held:)`**: pure; D10's run line. Script command and age from the open `script.started`; role from the open turn; `waiting on the owner` for an open owner turn or an unanswered question; paused per D4.

## Tests

- `test/daemon_test.rb`: `Daemon#run` in a thread with a temp `XDG_STATE_HOME`: the lock is held and `daemon.json` names this pid and `VERSION`; `Client.request(op: status)` answers D3's shape; a second `Daemon#run` exits 1 naming the first pid; after SIGTERM to the loop (call its stop) the socket and `daemon.json` are gone and the lock is free; an unknown op is refused; a too-long socket path is refused.
- `test/daemon_cli_test.rb`: `wf daemon status` with no daemon prints the not-running line and exits 3; with a daemon in a thread and two noted roots (one live run held by a test lock, one ordinary stale run) prints the daemon line and the live run `in a terminal`; `wf daemon start` with a recording systemd and the unit file present runs `systemctl --user start wf-daemon.service`; `wf daemon frob` says it is not built yet; `wf daemon status` works with `cwd` outside any repository.
- `test/views_daemon_test.rb`: `run_line` for an agent turn, a running script (age), an open owner step, an open question.
- `rake test` passes; AT-1 to AT-11 unchanged.

## Done when

`wf daemon run` in one shell and `wf daemon status` in another print the daemon's version, pid and the machine's live runs; `wf daemon start` with no unit starts a detached daemon that `status` then finds; and the tests above pass with `rake test` green.

## Deployment

Not applicable: nothing starts a daemon unless the owner runs `wf daemon start` or `run`; every other command is unchanged. Removal until 07: `kill <pid from daemon.json>` (SIGTERM) removes its socket and json.
