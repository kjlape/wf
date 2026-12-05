---
status: pitched
pitched: 2026-12-04
started: ~
completed: ~
audited: ~
slices: ~
---

# The wf daemon: runs that outlive the terminal

Roadmap cycle 3. A run should last as long as its work does, not as long as the terminal that started it. It should come back by itself after an unexpected shutdown, and stop cleanly for planned maintenance.

## Problem

**A run lives exactly as long as the process that started it.** `wf run` holds the terminal until the run ends. The TUI's `n` and resume put that process in a herdr tab instead, which helps only while herdr's server and the machine stay up. A run can take hours, mostly waiting on agents and on the owner, so it outlives a terminal more often than not.

**Anything that ends that process leaves the run stale.** That includes a closed terminal, an SSH session from the phone that drops, a crash, a server that goes down unexpectedly, or a kernel update that needs a reboot. Nothing notices. The run sits in the inbox as `stale` until the owner happens to look, and the agents in its tabs finish their turns with no runner listening. Then the owner resumes each run by hand, one `wf resume` at a time, from the directory it started in. `wf resume` already does the hard part, carrying a run on from its log. What's missing is something that calls it.

**There's no clean way to stop for maintenance.** Before a planned reboot, the owner's only option is to kill the runners, which leaves every run as if it had crashed: a script step cut off mid-test, an agent mid-turn with nobody listening. So the owner either waits for a quiet moment that may never come, or reboots and cleans up after.

**Unattended work isn't possible.** The cycle workflow builds a whole cycle "unattended, asking the owner only when it has to", but only while one terminal stays open the whole time. Signed runner events and peer to peer, later on the roadmap, both assume a runner that belongs to the machine, not to a terminal.

## Appetite

One cycle (M). The scope is one daemon per user: holding runs, starting them in the background, recovering them after an unexpected shutdown, and a graceful stop with pause and resume. It doesn't change how a run executes its workflow, and runs in a terminal keep working as they do today.

## Solution

### 1. One daemon per user, set up once

`wf daemon install` sets the daemon up as a user-level service. It starts when the machine boots, even on a server nobody logs into, and restarts if it crashes. It serves every project on the machine, using the project roots the cross-project inbox already knows. `wf daemon uninstall` removes it. Without it installed, wf works as it does today.

```
$ wf daemon install
wf: the daemon starts at boot and is running (wf 0.4.0, pid 41822)

$ wf daemon status
daemon    running since 09:12 (wf 0.4.0)
herdr     up, sessions restored
runs      3 live, 1 paused
  r-7a2e@acme/storefront   feedback   build_1   agent turn (dev)
  r-91c0@kjlape/grove      fix        approve   waiting on the owner
  r-20d4@wf                cycle      verify_3  script (bin/test)
  r-5be1@kjlape/shapenote  fix        paused 2026-12-04 08:58 by the owner (maintenance)
```

### 2. `--background`: hand a run to the daemon

`wf run --background` starts the run in the daemon and returns at once with the run id. `wf resume <run> --background` does the same for a stale run. The TUI's `n`, and its Enter-then-`y` resume, use the daemon when it's running, and a tab as today when it isn't. Without the flag, `wf run` holds the terminal as it does now.

```
$ wf run fix --background "fix the off-by-one in the scrubber"
wf: r-c41a started in the daemon (kjlape/shapenote, fix)
wf: follow it with: wf show r-c41a@kjlape/shapenote, or wf tui
```

Nothing else changes for a run in the daemon. Agents work in herdr tabs. The owner answers from `wf answer`, `wf reply` or the TUI, and agents post with `wf post`. The inbox and `wf show` show the run as they show any other. Owner steps still notify through herdr. A run is live while the daemon holds it, so nothing new treats it as stale.

### 3. Recovery after an unexpected shutdown

When the daemon starts, it finds every run it held that was live when it went down: after a crash, a power loss, an unexpected server shutdown, or a reboot it wasn't told about. It carries each one on from its current step, as `wf resume` does:
- it replays the workflow from the log;
- it reruns an open script step from the start;
- it keeps an open owner step or open question waiting, with nothing to redo;
- it picks up an open agent turn in the agent's own session, which herdr persists across the restart, so for herdr's agents this is seamless.

Before it adopts any agent session, the daemon waits until herdr is up and has restored its sessions. `wf daemon status` shows `herdr: waiting` meanwhile. Only when a session can't be restored does the turn reopen in a new tab, with the agent told what the log holds so far, as resume does today.

Each run's log records that it was recovered, when, and what was rerun. A run the daemon can't carry on is left `stale`, with the reason in the inbox and `wf show`, for the owner to resume or clean. Examples are a workflow no longer trusted, a worktree gone, or a log that diverges from the workflow. One run failing to recover doesn't stop the others.

The workflow's own environment comes back through the workflow. A run whose workflow set something up for itself, such as FaithBI's per-run cluster, gets it back the way the workflow decides. Most likely its setup step runs again when the recovered run's next step needs it.

### 4. A graceful stop for maintenance

`wf daemon stop` pauses every live run on the machine, whether it's in the daemon or in a terminal, then stops the daemon. The TUI has the same action.

- **Nothing new starts:** no run, and no step.
- **Each run's current step finishes.** An agent's turn ends with its result. A script step runs to its exit. Each result is recorded as usual.
- **Then the run pauses at that step boundary.** The log records the pause as the owner's, with when and why. A run in a terminal ends there, and its terminal is freed.
- **A step that can't finish without the owner pauses where it is.** That's an owner step, or an agent waiting on an owner question. It's already recorded, so nothing is lost.

While it waits, it says what it's waiting on:

```
$ wf daemon stop --why "kernel update"
wf: pausing 4 runs; no new steps will start
  r-91c0@kjlape/grove      paused (waiting on the owner)
  r-20d4@wf                verify_3  bin/test running (4m)
  r-7a2e@acme/storefront   build_1   agent turn (dev)
  r-c41a@kjlape/shapenote  paused (after review)
wf: waiting on 2 steps; ctrl-c leaves the rest to finish, wf daemon stop --now stops them
```

**How long it waits is configurable, with no limit by default.** The owner can set a timeout in wf's user config, or for one stop:

```toml
# ~/.config/wf/config.toml
[daemon]
stop_timeout = "none"    # the default: wait for every current step; or "15m"
```

```
$ wf daemon stop --timeout 10m
```

When the timeout runs out, the steps still running are stopped the way `--now` stops them. `--now` stops at once: a step still running is left as it would be after a crash, and is recovered when the daemon next starts. That's the one way a stop can lose work in progress, and it says so.

### 5. Paused runs wait for the owner

Paused runs stay paused, through any number of reboots, until the owner resumes them. A start after a graceful stop recovers nothing on its own, unlike a start after a crash.

```
$ wf daemon start
wf: the daemon is running; 4 runs are paused (wf daemon resume --all, or wf tui)

$ wf daemon resume --all
wf: resumed 4 runs (r-91c0@kjlape/grove, r-20d4@wf, r-7a2e@acme/storefront, r-c41a@kjlape/shapenote)
```

`wf daemon resume <run>` resumes one run. The TUI's inbox lists paused runs, with when and why, and Enter on one offers to resume it. A resumed run goes on from the step after the pause, in the daemon, wherever it ran before. The resume is recorded as the owner's too.

### 6. Restart, for an upgrade

`wf daemon restart` is a graceful stop and a start, and it resumes only the runs this restart paused. It's how the daemon moves onto a new wf after `wf self-update`. Until then, `wf daemon status` and the TUI's top line say the daemon is running an older version. A workflow pinned to a wf version that the new daemon can't run stays paused, with the reason, instead of resuming.

### Done when

1. A run started with `--background` returns the shell at once and delivers, with the owner answering from the TUI, without any terminal staying open.
2. After the machine is power-cycled mid-run, the daemon comes back at boot. It carries on a run that was in an agent turn (in the same herdr session) and a run that was in a script step (rerun), and both deliver with no owner action beyond their normal steps.
3. `wf daemon stop` before a planned reboot waits for a running script step and an agent turn to finish, pauses all runs (one of them a terminal run), and survives the reboot paused. `wf daemon resume --all` carries every run on from the step after its pause.
4. `wf daemon stop --timeout 1m` against a step that runs longer stops it, and the daemon recovers it on the next start.
5. `wf daemon restart` after `wf self-update` puts the daemon on the new version and resumes what it paused.

## Rabbit Holes

- **Herdr after a reboot.** The owner has checked that herdr brings claude's and pi's sessions back after a reboot (2026-12-05). What's left is knowing when herdr has finished, so the daemon doesn't race it and open a new tab for a session that was about to come back. Settle that first. For any other agent herdr can't restore, the fallback (a new tab told what the log holds) is the design, not a bug to chase. If herdr needs its own server started at boot, the daemon waits for it rather than managing it.
- **Making the daemon a second runner.** It's tempting to give the daemon its own way of executing workflows. A run in the daemon has to behave exactly like a run in a terminal: the same log, the same lock, the same resume. Hold runs the way a terminal does, and keep one runner.
- **Recovering every stale run.** The daemon could sweep every stale run on the machine at start. Some of those are runs the owner abandoned weeks ago, and resuming them unasked would spend agent turns on dead work. It recovers only runs it held. A stale terminal run comes to it through `wf resume --background`.
- **Pausing in the middle of a step.** Stopping an agent mid-turn or a script mid-run and continuing later from the same spot means snapshotting processes. The step boundary is the unit: let it finish, or rerun it.
- **The service manager.** Starting at boot without a login on Linux means a user service that lingers (systemd, with `loginctl enable-linger`). On a Mac it would be launchd. Support the owner's Linux machines first. Don't build an abstraction over service managers for one other platform.
- **A daemon per project.** One per project would give stronger isolation between clients, but `stop --all` before a reboot would then mean finding every daemon. Client data already stays separate in each project's root. One daemon per user reads and writes those roots as the terminal runner does.
- **Talking to the daemon over a socket API.** The log and the lock already say everything about a run. If the CLI needs to ask the daemon something (start this, pause everything), keep that channel to those few requests. Answers and results still go through the log.

## No Gos

- Doesn't pause, stop or cancel a single run (resuming one is in).
- Doesn't recover runs it didn't hold, or runs left stale before it was installed.
- Doesn't make `--background` the default; `wf run` still holds the terminal without it.
- Doesn't run on more than one machine, or hand runs between machines.
- Doesn't change what a workflow can do, how steps run, or the event log beyond recording a recovery, a pause and a resume.
- Doesn't sign runner events; that's the next cycle.
- Doesn't support macOS or service managers other than the owner's Linux one.
- Doesn't manage herdr's server, or any service a workflow sets up.
