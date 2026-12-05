# 07: the daemon installs as a user service

Status: not started.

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
