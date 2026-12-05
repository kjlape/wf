# 14: reboots in the simulation

Status: not started.

- **Depends on:** 07, 08, 09, 10 (and so 01–06). Best after 11 and 13 too, so the run checks the merged branch. **Parallel with:** none (wave 4).
- **Size:** M (shell and Ruby harness, outside `lib/`; not counted against the 200-line budget, which is for `lib/`).
- **Files:** `spikes/reboot-sim/` moved to `e2e/reboot-sim/` (`git mv`; SPIKES.md's link updated), `e2e/reboot-sim/sim` (adds `install-wf`, `check <name>`), new `e2e/reboot-sim/Containerfile` changes (none expected beyond what wf needs: `ruby`, `git`), new `e2e/reboot-sim/project/` (a tiny repository and its `workflow.rb`), new `e2e/reboot-sim/checks/{power-cycle,planned-reboot,stop-timeout}.sh`, `Rakefile` (`rake e2e:reboot`, never part of `rake test`), `README.md` or `e2e/reboot-sim/README.md` (how to run it).

**Job:** When the daemon changes, the developer can prove in one command that runs survive a power cut, a planned reboot and a stop timeout, with real agents in herdr, observed via `rake e2e:reboot` printing `ok` for each of the three checks (done check 6, covering checks 2 to 4).

## Goal

The spike's simulation (SPIKES.md, "Reboot simulation"), made repeatable and pointed at wf: systemd as PID 1, the user lingering, herdr's user service, wf installed from this checkout with `wf daemon install`, real claude and pi from the host, credentials copied in as the spike does (never into the image).

## Behavior

- **`sim install-wf`**: builds the gem from the checkout (`bin/install` path), installs it in the container as the user `wf`, runs `wf owner init`, trusts the project's workflow, `herdr integration install claude|pi`, `wf daemon install`; checks `systemctl --user is-enabled wf-daemon.service` and `loginctl show-user wf -p Linger`.
- **The project** (`e2e/reboot-sim/project/workflow.rb`): one workflow with an agent step whose prompt makes the agent run a slow shell command before `wf done` (so a cut lands mid-turn), a script step that sleeps long enough to be cut (`bin/slow`, 60 s by default, an env var shortens it), and a final script step that writes a marker. Agents launched with the model and settings that need no permission prompt after a restore (the spike's finding: launch flags are dropped; a permission mode set in the agent's own settings survives).
- **`checks/power-cycle.sh`** (done check 2): start run A with `--background` until it is in the agent turn, run B until it is in the slow script; `sim power-cycle`; then wait (bounded, 10 min) until both logs have `run.recovered` (A: `session.opened{adopted: true}` with the recorded tab id; B: a second `script.started` for the slow step) and both end `done`, with no owner action.
- **`checks/planned-reboot.sh`** (done check 3): run A in the daemon in its agent turn, run B in the daemon in the slow script, run C in a terminal (`sim as-wf` with `setsid wf run ...` so it has no daemon) in an owner step; `wf daemon stop --why "e2e"`; assert it waited for A's turn and B's script to end, all three have `run.paused{why: "e2e"}`, the daemon exited; `sim reboot`; assert all three still paused and the daemon running with no `run.recovered`; `wf daemon resume --all`; answer C's owner step with `wf answer`; all three end `done`, each `step.entered` after its pause being the step after it.
- **`checks/stop-timeout.sh`** (done check 4): run B in the slow script (unshortened); `wf daemon stop --timeout 1m`; assert exit 1, no `script.ended` for it, no `run.paused`; `wf daemon start`; assert `run.recovered{rerun: true}` and `done`.
- **`rake e2e:reboot`**: `sim build`, `sim up`, `sim install-wf`, the three checks (each prints `ok <check>` or the failing assertion with the run's `wf show` and the daemon's journal tail), `sim down`. Skips with a message when podman isn't on PATH. `WF_SIM_KEEP=1` leaves the machine up.

## Tests

The checks are the tests. `rake test` stays as it is (it never starts podman). A unit test for any Ruby helper the checks use (e.g. a log assertion script) goes in `test/`.

## Done when

`rake e2e:reboot` passes all three checks twice in a row on the owner's workstation, and the slice's Status line records the date, herdr, claude and pi versions, and how long each check took.

## Deployment

Not applicable: a developer tool. Credentials stay in the container, which `sim down` removes.
