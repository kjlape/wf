# 07: the daemon installs as a user service

Status: done (2026-12-05). `rake test`: 902 runs, 0 failures.

- **Depends on:** 01. **Parallel with:** 05, 06 (wave 1).
- **Size:** M, est ~130 LOC (bottom-up ~85 × 1.5). **Axis:** operation (install and uninstall).
- **Files:** `lib/wf/daemon/systemd.rb` (`install!`, `uninstall!`, `unit_text`, `linger?`), new `lib/wf/daemon/commands/install.rb`, `lib/wf/daemon/commands/uninstall.rb`.

**Job:** When the owner runs `wf daemon install` on a Linux machine, the daemon starts at boot with no login and restarts if it crashes, observed via `wf: the daemon starts at boot and is running (wf 0.4.0, pid 41822)` and the unit file `~/.config/systemd/user/wf-daemon.service`.

## Goal

Overview D9: systemd user service with linger, and nothing else (pitch, Rabbit Holes: no service-manager abstraction; No Gos: no macOS).

## Behavior

- **`wf daemon install`**: refuses without `systemctl` on PATH (`wf daemon install needs systemd's user manager (systemctl --user); wf works without the daemon`), exit 1. Writes `$XDG_CONFIG_HOME/systemd/user/wf-daemon.service` (D9's text, with `ExecStart=<bin_dir>/wf daemon run` and `Environment=PATH=<this PATH>`), then `systemctl --user daemon-reload`, `systemctl --user enable --now wf-daemon.service`, and `loginctl enable-linger <user>` unless `loginctl show-user <user> --property=Linger` prints `Linger=yes`. Waits up to 10 s for `status` and prints the pitch's line. A second install rewrites the unit (a changed PATH or bin dir) and restarts nothing that's running unless the unit changed, then says `wf: the unit changed; wf daemon restart picks it up`.
- **`<bin_dir>`**: `WF_BIN_DIR` when set (the installed shim's directory), else the checkout's `exe/`, as `CLI#bin_dir`; from a checkout it says `wf: installed from a checkout (<dir>); bin/install puts wf on PATH first` but goes on.
- **`wf daemon uninstall`**: refuses while the daemon holds a live run (`wf: the daemon holds <n> live runs; wf daemon stop first`), else `systemctl --user disable --now wf-daemon.service`, removes the unit, `daemon-reload`, and prints `wf: removed; linger is left on (loginctl disable-linger <user> turns it off)`. Not installed: says so, exit 0.
- **`Daemon::Systemd`** runs every command through `run:`; a failed command is one line naming the command and its stderr, exit 1.
- `wf daemon start` (01) already prefers `systemctl --user start` once the unit exists.

## Tests

- `test/daemon_install_test.rb` with a recording `run:` and a temp `XDG_CONFIG_HOME`:
  - install writes the unit exactly (D9: `After=herdr.service`, no `Wants=`, `Restart=on-failure`, `KillMode=control-group`, the ExecStart and PATH lines) and runs `daemon-reload`, `enable --now`, `show-user`, `enable-linger` in that order; with `Linger=yes` it skips `enable-linger`;
  - the status wait succeeds against a daemon in a thread (the recorder starts it on `enable --now`);
  - no `systemctl`: refused, nothing written;
  - a failing `enable --now` is reported with its stderr;
  - uninstall with a held live run refuses; without one it runs `disable --now`, removes the file, `daemon-reload`.
- `rake test` passes.

## Done when

`wf daemon install` with a recording command runner writes the unit file shown in the overview, enables it with `--now`, turns on linger only when it is off, and prints the running line; uninstall refuses while runs are held and otherwise removes it; and `rake test` passes.

## Deployment

- **Order:** after 01 (the unit runs `wf daemon run`). Useful alone: the daemon holds nothing until 05, but it starts at boot.
- **Rollback:** `wf daemon uninstall`, or by hand `systemctl --user disable --now wf-daemon.service` and remove the unit.
- **Post-deploy verification:** on the owner's machine, `systemctl --user is-enabled wf-daemon.service` → `enabled`; `loginctl show-user $USER -p Linger` → `Linger=yes`; `wf daemon status` → running. (Real use is checked in 14 and 15.)

## Decisions

- Start's status wait moved to `Command::Context` (`#status`, `#await_status`), shared by `start` and `install`. `await_status` prints the "did not answer within <n> s; see <log>" line itself and returns nil.
- `Systemd#install!(bin_dir:, path:, user:, start: true)` writes the unit and runs every command; it returns whether an existing unit's text changed. A failing command raises `Systemd::Failed` with `<argv> failed: <stderr>`; the commands print it as `wf: <message>`, exit 1. A command that can't be spawned (`SystemCallError`) fails the same way.
- "The unit changed" is said only when the daemon was already running before install: `enable --now` starts a stopped service with the new unit, so there is nothing to pick up. Install never restarts.
- A daemon running with no unit installed was started without systemd (`wf daemon start` detached). Install then runs `enable` without `--now`, so systemd doesn't start a second daemon that fails on the lock and restart-loops, and says `wf: the daemon was started without systemd; wf daemon restart moves it under systemd`.
- Linger: `loginctl show-user <user> --property=Linger` failing (logind doesn't know a user with no session and no linger) counts as off, so `enable-linger` runs. `<user>` is `$USER`, else the process's user (`Systemd.user(env)`).
- "systemctl on PATH" is a search of the env's PATH for an executable `systemctl`; tests put a stand-in there that is never run.
- The unit quotes `ExecStart`'s program and the `Environment=` assignment when they contain a space, and doubles `%`, as systemd reads them.
- The checkout note goes to stderr; install goes on.
- uninstall counts the status answer's `held` (empty until 05); with the daemon down it counts 0. Not installed: `wf: wf-daemon.service is not installed; nothing to remove`, exit 0. A failing `disable --now` leaves the unit file in place.
- **Addendum (follow-up): uninstall counts live runs only.** Counting every `held` entry refused for entries that hold no live run: those kept for recovery (a crashed run) and reserved ones (pid nil). Now an entry counts when its run's lock is held (`Store#live?`): `wf: the daemon holds 1 live run` / `2 live runs; wf daemon stop first`, exit 1. An entry whose run is running but not live (a crash, recovery's) does not refuse; uninstall goes on after `wf: <n> crashed run waits` / `runs wait for recovery; without the service, only wf daemon start recovers it` / `them` on stderr. Reserved entries and unreadable logs count as neither. Tests in `test/daemon_install_test.rb`.
