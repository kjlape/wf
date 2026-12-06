# 15: a real machine reboot

Status: waits on the owner (after 14 passes).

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
