# The reboot simulation

`rake e2e:reboot` proves, with real agents in herdr, that runs survive a power cut, a planned reboot, a clean reboot without `wf daemon stop` and a stop timeout (the daemon pitch's done checks 2 to 4, and slice 15's finding). It is not part of `rake test`: it needs podman, takes about ten minutes and spends a few cheap agent turns (claude with haiku).

```sh
rake e2e:reboot                                  # build, boot, install wf, the four checks, remove the machine
WF_SIM_KEEP=1 rake e2e:reboot                    # leave the machine up afterwards (e2e/reboot-sim/sim down removes it)
WF_SIM_CHECKS="stop-timeout" rake e2e:reboot     # only some checks
```

Each check prints `ok <check> (<seconds>s)`, or `FAIL <check>: <what>` followed by each run's `wf show`, `wf daemon status` and the user journal's tail.

## The machine

A podman container with systemd as PID 1 (SPIKES.md, "Reboot simulation"): the user `wf` lingers, herdr's server is a user service started at boot, and `wf daemon install` adds wf's. Its disk survives `sim power-cycle` (SIGKILL to every process, then boot), `sim reboot` (systemd shuts down in order, then boot) and `sim systemctl-reboot` (the same, started by `systemctl reboot` inside, as `sudo reboot` is).

herdr, claude, pi and Ruby are the host's, mounted read-only: each is found on the host's PATH (through `mise which` when mise is there), or named by `WF_SIM_HERDR`, `WF_SIM_CLAUDE`, `WF_SIM_PI` (a binary, named `herdr`, `claude`, `pi`) and `WF_SIM_RUBY` (a prefix). The Ruby is mounted at its own path, since its prefix is compiled in. claude's and pi's credentials are copied into the container's home at `sim up`, never into the image, and go with the container at `sim down`.

`sim install-wf` builds the gem from this checkout and installs it as `wf` does from a release (`bin/install-gem`, its dependencies from the host Ruby's gem cache, no network), copies `project/` to `~/proj` as a git repository, runs `wf owner init`, trusts the workflow, installs herdr's claude and pi integrations, opens `~/proj` as a herdr workspace, and runs `wf daemon install`.

## The project and the checks

`project/workflow.rb` has three workflows, each a long step and then `mark`: `turn` (an agent runs `bin/think`, then `wf done`), `script` (`bin/slow`) and `owner` (an owner step). A check sets the lengths in `~/proj/.e2e/think` and `.e2e/slow`.

| Check | Done check | What it does |
|---|---|---|
| `checks/power-cycle.sh` | 2 | A in its agent turn, B in its slow script, in the daemon; power cut; the daemon comes back at boot, adopts A's agent in its tab, reruns B's script; both end done |
| `checks/planned-reboot.sh` | 3 | A and B in the daemon, C in a terminal at an owner step; `wf daemon stop` waits for A's turn and B's script, pauses all three; reboot; still paused, nothing recovered; `wf daemon resume --all`, the owner answers C; each goes on at `mark` and ends done |
| `checks/clean-reboot.sh` | 15 | A in its agent turn, B in its slow script, in the daemon; herdr's service stops first (as on a real machine whose shutdown took herdr before wf), and A's runner leaves the run for recovery instead of ending it; `systemctl reboot` with no `wf daemon stop` SIGTERMs B's; after boot the daemon recovers both, A adopts its tab, neither has a `run.ended{cause: error}`, both end done |
| `checks/stop-timeout.sh` | 4 | B in a 150 s script; `wf daemon stop --timeout 1m` stops it mid-step (exit 1, no `script.ended`, no pause); `wf daemon start` recovers it and reruns the step |

`sim sh` opens a shell as `wf` on a kept machine; `sim journal [n]` prints the user journal.
