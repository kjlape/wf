---
status: complete
pitched: 2026-12-08
started: 2026-12-10
completed: 2026-12-11
audited: ~
slices: cycles/archive/detach/
---

# wf detach: hand a running run to the daemon

A run started in a terminal should be able to move into the daemon without ending, as easily as starting it with `--background`.

## Problem

**The owner has to decide where a run lives before it starts.** `wf run --background` puts a run in the daemon, while `wf run` holds the terminal until the run ends. The owner often only learns which one they wanted later on. A "quick fix" turns into an hour of agent turns, the owner needs the terminal back, the laptop needs to sleep, or the SSH session from the phone is about to drop.

**The obvious way out destroys the run.** Ctrl-C ends the run as `interrupted`, for good, and `wf resume` refuses it. Agents still mid-turn in their tabs lose the run behind them.

**The way that works is a trick.** Suspend the runner, kill it with a signal that isn't Ctrl-C so the run is left stale, as if it had crashed, then `wf resume <run> --background`. That only works if the owner knows exactly which signal to send. It also records a crash that never happened, and it cuts off any script step that's running, such as a test suite that's halfway through. Nobody should need to know this to keep their work.

The same applies to a run the TUI opened in a herdr tab when the daemon wasn't running. Once the daemon is up, there's no clean way to move that run into it.

## Appetite

Small batch (S): a few days. The scope is moving a live run that isn't in the daemon into the daemon, from the command line, from the TUI, or from the run's own terminal. It doesn't change how runs execute, and it doesn't change `--background`, recovery or stopping.

## Solution

### 1. `wf detach <run>`

Run from any shell, `wf detach <run>` asks the run's foreground runner to hand the run to the daemon. The run doesn't end and nothing in it starts over. The daemon carries it on from where it was. The foreground process exits 0, and its terminal is free again.

```
$ wf detach r-c41a@example/notes
wf: r-c41a is now in the daemon (example/notes, fix, at build_1)
wf: follow it with: wf show r-c41a@example/notes, or wf tui
```

The terminal the run was in shows:

```
wf: r-c41a detached to the daemon; this terminal is free
```

A run id written without a project, such as `r-c41a`, resolves the way `wf show` and `wf resume` already resolve run ids.

### 2. From the run's own terminal

When a foreground run starts, it prints one line saying how to detach it:

```
wf: r-c41a started (fix); wf detach r-c41a moves it to the daemon
```

In that terminal the owner can also press a detach key, chosen while shaping the slices, that does what `wf detach` does. The key can't be Ctrl-C, which keeps its current meaning of ending the run.

### 3. In the TUI

When a run isn't in the daemon, its row in the inbox shows that it's held by a terminal. One key detaches it, the same way Enter-then-`y` resumes a stale run. Runs in the daemon don't offer the key.

### 4. When the handover happens

- **Waiting on an agent turn or on the owner:** at once. The agent keeps working in its tab, and a pending question stays pending. When the daemon picks the run up, it watches the same tab and the same question.
- **A script step running:** the runner waits for the script to finish, then hands over. Meanwhile `wf detach` reports that it's waiting and names the step. A second `wf detach` doesn't make it hurry.

```
$ wf detach r-20d4@wf
wf: r-20d4 is running a script (verify_3: bin/test); it moves to the daemon when the script ends
```

- **Between steps:** at the next step boundary.

The run's history in `wf show` records that the run moved to the daemon, and when. It isn't recorded as a crash or as stale.

### 5. Refusals that leave the run alone

Each of these says why, and the run carries on exactly where it is:

```
$ wf detach r-c41a
wf: the daemon is not running; wf daemon start (or wf daemon install), then wf detach r-c41a

$ wf detach r-7a2e
wf: r-7a2e is already in the daemon

$ wf detach r-91c0
wf: r-91c0 is stale (no runner holds it); wf resume r-91c0 --background

$ wf detach r-5be1
wf: r-5be1 has ended
```

If the daemon can't take the run during the handover, for example because it shuts down at that moment, the foreground runner keeps the run and says so. A run is never left with nobody holding it.

## Rabbit Holes

**Moving a running script into the daemon.** It's tempting to re-parent the running process so that detaching is instant even in the middle of a script. Scripts belong to the process that runs them, and taking one over (its output, its exit status, its process group) is fragile and depends on the platform. Waiting for the step to end is the honest answer. If waiting turns out to be too slow in practice, the fix is a separate pitch, not this one.

**Taking over the run's lock.** Don't let the daemon grab the run while the foreground runner still believes it holds it. The handover is "the foreground lets go, then the daemon takes it", and both must agree. Otherwise two runners can drive one run, which is the bug the run lock exists to prevent.

**Making Ctrl-C detach instead of end.** It's tempting because Ctrl-C is what people press. But some owners do mean "stop this run", and changing that silently would be worse than the trick it replaces. A clear detach key plus the start-up hint is enough. Changing Ctrl-C can be a separate decision.

**Shell job control.** Don't try to integrate with `bg`, `disown` or terminal multiplexers' detach. They keep the same process alive, which doesn't survive the terminal or the machine the way the daemon does.

## No Gos

- No `wf attach`: there's no moving a run from the daemon back into a terminal.
- Doesn't change what Ctrl-C does in a foreground run.
- Doesn't detach a run held by another user's runner, or by a runner on another machine.
- Doesn't start the daemon if it isn't running. Detach refuses and says how to start it.
- Doesn't hurry, cut off or restart a script step that's running.
- Doesn't change `wf run --background`, `wf resume --background`, recovery or `wf daemon stop`.
