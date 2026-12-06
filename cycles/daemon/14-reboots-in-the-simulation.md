# 14: reboots in the simulation

Status: done (2026-12-05). herdr 0.9.5, claude 2.1.337 (haiku), pi 1.8.0 (integration installed, not launched), host Ruby 4.0.6, podman 6.1.4. `rake e2e:reboot` passed all three checks twice in a row (about 200 s each, build cached): power-cycle 67 s and 67 s, planned-reboot 57 s and 56 s, stop-timeout 70 s and 69 s; each check had also passed once on its own before. Two `lib/` bugs it found are fixed (Decisions). `rake test`: 1036 runs, 0 failures.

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

## Decisions (made while building)

- **Bugs the simulation found in `lib/`, each fixed test-first:**
  - **A restored pane is `pane_not_found` for about 1.5 s.** At boot herdr lists a restored tab at once, but answers `pane_not_found` for its pane until it has respawned it. The daemon starts beside herdr (both at `default.target`), asked in that window, called the tab lost, and reopened the turn in a second tab while herdr brought the first one back. `Adapters::Herdr#await_agent` now polls through `pane_not_found` within the restore grace, as it polls through the shell; a tab missing from `tab get` is still lost at once (D7).
  - **A restored agent has lost its tab's environment.** herdr relaunches `claude --resume <id>` in a fresh shell, without the `--env` (and the `export PATH=...`) its tab was opened with, so its `wf done` failed with `missing WF_STATE_DIR, WF_RUN, WF_ROLE` and the recovered turn ended `no_result`. `Runner#agent_wf(session)`: every command wf types into an adopted tab (the reminder, a later turn's finish lines, a delivered answer) is `env WF_STATE_DIR=<root> WF_RUN=<run> WF_ROLE=<role> <wf_bin_dir>/wf ...`; a tab wf opened itself still gets plain `wf`. A later turn's earlier-steps section spells the base commit (`git diff <sha>`) and the run (`<wf> show <run>`) for an adopted tab too, since `$WF_BASE` and `$WF_RUN` are not in its shell (review follow-up). This is a choice the owner may want to revisit (an alternative: `wf done` finding its run from `HERDR_PANE_ID`, which herdr does restore).
- **Names:** image `wf-e2e-reboot-sim`, container `wf-e2e` (the spike's `wf-reboot-sim` and `wfsim` are left alone). `sim` gains `install-wf`, `check <name>`, `journal [n]` and `rmi`; `sim down` ignores a missing container.
- **The host's Ruby, not the image's.** The Ruby is mounted read-only at its own prefix, since its prefix and libruby's rpath are compiled in; the image gets the libraries it links (`libyaml libffi gmp openssl`) and `jq` for the checks. A mise-installed Ruby's rubygems plugin runs `mise reshim` after `gem install`, so `sim up` puts a no-op `mise` in `/usr/local/bin`. herdr, claude and pi are found with `mise which` (else PATH), or `WF_SIM_*`, and mounted at `/opt/host/<tool>/`, linked from the image so herdr's unit starts at the first boot.
- **Installing:** `bin/install-gem --local --cache` with the gem built from the checkout (label: short sha, `+dirty` as `bin/install` says) and its dependencies from the host Ruby's gem cache, so no network; `bin/install` itself would need the checkout and its git inside the container. It runs as `wf` through `podman exec` with `USER`, `HOME`, `XDG_RUNTIME_DIR` and `DBUS_SESSION_BUS_ADDRESS` set, which is enough for `systemctl --user` and `wf daemon install`.
- **herdr's workspace** is opened with `herdr worktree open --cwd ~/proj --path ~/proj`: only a workspace opened as a worktree carries `worktree.repo_root`, which the adapter matches outside a pane; `workspace create` has none.
- **Three workflows, not one** (`turn`, `script`, `owner`, each a long step then `mark`), so B reaches its script without first spending an agent turn, and C has an owner step. The lengths are files (`~/proj/.e2e/think`, `.e2e/slow`), not env vars: a daemon child's env is the unit's, not the check's.
- **claude's settings** in the container: `model: haiku`, `permissions.allow: ["Bash"]`, `defaultMode: "auto"`. With `acceptEdits`, claude 2.1.337 asked "Make auto mode your default permission mode?" at a later launch, and the dialog swallowed wf's prompt. The agent turn is claude alone; pi's integration is installed but no workflow launches pi.
- **power-cycle** cuts 12 s after A's `turn.started`, so herdr has saved the tab and the agent is inside `bin/think` (45 s); it asserts neither A nor B finished before the cut.
- **stop-timeout's script is 150 s, not 60 s:** with a 1 m timeout, a 60 s script started a few seconds before the stop ends before the kill. The rerun is shortened to 5 s before `wf daemon start`.
- **planned-reboot runs `wf daemon start` before `wf daemon resume --all`.** The container shares the host kernel's boot id, so the stop request outlives a simulated reboot (a real reboot changes the boot id and drops it, D5). C is `setsid -f wf run owner ...` under `sim as-wf`, its id read from its output.
- **The checks run on the host**, each wf call a `podman exec`; assertions are `jq` over `wf events`, so there is no Ruby helper and no unit test for one.
- **`rake e2e:reboot`** runs `sim down` first (a machine left by an interrupted run), then build, up, install-wf, each check, and `sim down` unless `WF_SIM_KEEP=1`; `WF_SIM_CHECKS` picks checks. `e2e/reboot-sim/README.md` says how to run it.

## Deployment

Not applicable: a developer tool. Credentials stay in the container, which `sim down` removes.
