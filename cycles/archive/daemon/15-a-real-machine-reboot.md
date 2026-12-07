# 15: a real machine reboot

Status: done 2026-12-05. Steps 5 to 7 passed on a real hard reset (r-ebb8); steps 8 and 9 passed; a clean reboot without `wf daemon stop` found a bug, fixed and passed after (see Results).

- **Depends on:** 14 (the simulation passes), 11 (restart), 13 (the TUI). **Parallel with:** none (wave 5).
- **Size:** owner. **Files:** this file only (the result goes in its Status line and in ROADMAP's Done row).

**Job:** When the simulation passes, the owner sees on a real machine reachable over SSH that a run mid-agent-turn survives a real reboot and delivers, observed via that run's log (`run.recovered`, `session.opened{adopted: true}`, `run.ended{cause: done}`) (done check 7).

## Goal

The one end-to-end test the simulation can't stand in for: a real kernel and hardware reboot (network timing, `/tmp`, the owner's own agents and herdr setup).

## The checklist

On the machine (over SSH, from the phone if that's how it's used):

1. `wf self-update` (or `bin/install` from the merged branch); `wf --version`.
2. `wf daemon install`. Expect `the daemon starts at boot and is running`. Then `systemctl --user is-enabled wf-daemon.service` → `enabled`; `loginctl show-user $USER -p Linger` → `Linger=yes`; `systemctl --user is-enabled herdr.service` (herdr's own unit; set it up per herdr's docs if absent: wf doesn't).
3. In a real project (`~/src/app`): `wf run fix --background "<a small real change>"`. Close the SSH session.
4. Reconnect; `wf daemon status` shows the run in its agent turn. Wait until the agent is visibly working (`g` in the TUI, or herdr).
5. **Unplanned:** `sudo systemctl reboot --force --force` (no clean shutdown) or cut the power. Reconnect after boot.
6. `wf daemon status`: `herdr up`, the run live in the daemon. `wf show <run>`: `run.recovered`, the dev tab adopted (same tab id), no second dev tab in herdr.
7. Answer its owner steps from `wf tui`; it delivers.
8. **Planned:** start another `--background` run and a terminal `wf run` in an owner step; `wf daemon stop --why "kernel update"`; `sudo reboot`; after boot, `wf daemon start` says 2 runs are paused; `wf daemon resume --all`; both deliver.
9. **Upgrade:** with a newer release available, `wf self-update`; `wf daemon status` names the older daemon; `wf daemon restart`; status shows the new version and the runs it paused resumed.
10. Record here: date, wf, herdr, agent CLI versions, how long the daemon took after boot to recover (step 6), and anything that differed from the simulation. A failure becomes a fix slice in this cycle, or a pitch-level finding.

## Done when

Steps 5 to 7 pass on a real reboot and the Status line says so with the run id; steps 8 and 9 are recorded either way.

## Deployment

The owner's machine runs the daemon from here on; `wf daemon uninstall` takes it out.

## Addendum: a clean reboot without `wf daemon stop`

On a real machine, a clean `sudo reboot` with no `wf daemon stop` first ended a `--background` run in its agent turn in error: herdr's server was shutting down while the run's runner polled its agent, the runner took herdr's `server is shutting down` as a failed command and appended `run.ended{cause: error}`, so after boot the daemon had nothing to recover, though herdr restored the agent's tab and resumed it. (On that machine herdr went down before wf's daemon; the units' `After=herdr.service` order alone would stop the daemon first.)

Fixed by telling herdr going away from a failed command: herdr's "shutting down" and "not running" answers raise `Adapter::Unavailable`, and a runner that meets it under a step writes nothing and exits 69, leaving the run running and unheld, as a crash leaves it, for the daemon's recovery or `wf resume` once herdr is back. SIGTERM and SIGHUP mid-step already left runs that way, now under test. `rake e2e:reboot` gained `checks/clean-reboot.sh`: herdr's service stops first, then `systemctl reboot` with no `wf daemon stop`; after boot both runs are recovered, the agent adopted in its tab, and both end done. See DECISIONS, cycle daemon.

## Results (2026-12-05)

On a real Linux laptop reachable over SSH: wf 0.3.0 installed from branch `daemon` with `bin/install` (system Ruby), herdr 0.9.5 under a `herdr.service` user unit (`ExecStart=herdr server`, the login shell's PATH, `WantedBy=default.target`), claude 2.1.337 with haiku (the model and `Bash` permission in the project's `.claude/settings.json`, the folder trusted in claude's own config). A throwaway project: this cycle's `e2e/reboot-sim/project`, the `turn` workflow with a long `bin/think`. pi was not exercised.

| Step | Run | Result |
|---|---|---|
| 1, 2: install | | `wf daemon install` enabled the unit and linger; herdr's unit was written by hand |
| 3 to 7: hard reset (`systemctl reboot --force --force`) mid agent turn | r-ebb8 | passed. herdr and the daemon started 22 s after power-on; `run.recovered{kind: agent}` about 5 s after the daemon; `session.opened{adopted: true}` in the same tab; no second tab; the restored agent's `wf done` reported and the run ended done |
| 8: planned (`wf daemon stop --why "kernel update"`, `sudo reboot`) | r-53c4 (background, agent), r-1dec (terminal, owner step) | passed. The stop took 29 s; at boot the daemon (from its unit) listed both paused; `wf daemon resume --all` resumed both; both ended done |
| 9: upgrade (`bin/install` of a newer build, `wf daemon restart`) | r-605e | passed: paused, the daemon back on the new build, resumed, done. Found: status did not name the older daemon, since both builds were 0.3.0; fixed, status now compares builds |
| extra: a clean `sudo reboot` with no `wf daemon stop` | first try: a run ended in error (the addendum above); after the fix: r-b4a8 | passed after the fix: recovered, adopted in its tab, done. On that boot systemd stopped the daemon before herdr, so the runner met SIGTERM, not herdr going away; that order is covered by `checks/clean-reboot.sh` |

Also found: `wf daemon status` said `herdr unknown` after a boot with nothing to recover; it now asks herdr itself.
