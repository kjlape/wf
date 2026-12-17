---
status: complete
pitched: 2026-12-10
started: 2026-12-10
completed: 2026-12-10
audited: ~
slices: cycles/archive/multiplexers/
---

# Multiplexers: herdr as one backend of many, and tmux as the second

wf launches every agent in a herdr tab. herdr was the right first choice: it reports when an agent's turn ends, and it restores agents after a reboot. But many owners already live in tmux and will not adopt a second multiplexer to try wf. The design always meant herdr to be one backend behind a small interface. This pitch makes that real, and it ships tmux as the first alternative.

## Problem

**wf only works for people who run herdr.** `mux :tmux` is accepted in a workflow and then refused when the run starts ("not implemented yet"). An owner who works in tmux has to install herdr, learn it and keep its server running before a single run works.

**herdr leaks out of the adapter.** The interface between the runner and the multiplexer is small, but herdr shows up all around it:
- `wf clean`, the TUI and the daemon build a herdr adapter themselves, whatever the run's workflow declared.
- The daemon's status has a `herdr` line and nothing else. Recovery waits on herdr's server even for a run that would never use herdr.
- The log records `tab_id` and `group_id` in herdr's own terms, and `wf show` prints them.
- Messages say "herdr is not running" and "no herdr here".
- The environment carried to background runs and to the user service names only herdr's variables.

So a second backend would need edits all over the code. A run that used tmux could then be cleaned, resumed or recovered through herdr by mistake.

## Appetite

One cycle (M). The scope is the multiplexer seam (each run uses the multiplexer it was started with, everywhere), neutral words in the log and output, and a tmux backend that runs agents, resumes them, and works with the TUI's notifications, `g`, `n` and `y`. A run without any multiplexer is a later pitch, but nothing here should stand in its way.

## Owner decisions (binding)

These were settled with the owner before the pitch and are not reopened by the cycle:

1. **tmux has no agent status.** wf can't tell from tmux whether an agent is busy or idle, so a tmux run tracks liveness only: whether something other than the shell holds the pane's foreground. A turn ends when the agent posts its result, or at the turn timeout, as on any multiplexer without status.
2. **One tmux session per run.** Each agent gets a window in it. That is the tmux counterpart of the herdr workspace a run gets around its worktree.
3. **The workflow chooses.** `mux :herdr` (the default) or `mux :tmux` in `workflow.rb`. The run records the multiplexer it used, so `wf clean`, `wf resume`, the daemon and the TUI each use that run's own multiplexer. There is no machine-wide default and no auto-detection.
4. **Running without any multiplexer is out of scope.** It comes in a later pitch. The design stays ready for it.
5. **Neutral words.** New events record which multiplexer the run used, plus window and pane ids in neutral terms. Everything that reads the log accepts both the old herdr fields and the new ones. `wf show` uses the neutral words too.
6. **Daemon status: one line per multiplexer**, for example `herdr up` and `tmux not installed`. The JSON answer gets a `muxes` object and keeps its `herdr` key for older clients. Recovery waits on the multiplexer each run actually uses.
7. **The TUI on tmux:**
   - `g` switches the owner's tmux client to the run's session and window when the TUI runs inside tmux. Otherwise it shows the attach command.
   - Notifications appear as a tmux message.
   - `n` and `y` start the run in a new tmux window when the TUI runs inside tmux. Otherwise they show the shell command.
8. **The owner reviews the slice plan before building starts.**

After the plan was drafted, the owner answered its questions (cycle overview, D15 to D27). The tmux spike in SPIKES.md backs the facts.

9. **What the log records.** `workflow.bound` records the run's multiplexer once, as its kind and, for tmux, its server socket. `session.opened` records the multiplexer and the window and pane ids. `group.opened` records the multiplexer and the group id. Readers still accept the old `tab_id`, `pane_id` and `group_id`.
10. **Session names.** A run's tmux session is named `wf-<project>-<run>`, with anything outside letters, digits, `_` and `-` replaced by `_`. wf addresses sessions, windows and panes by the ids tmux gives them. The name is only for people.
11. **`mux :tmux, session:` is gone.** It becomes a clear load error, and a migrate note explains it.
12. **Which tmux server.** Runs use the user's default tmux server. `mux :tmux, socket: "name"` picks another, the one `tmux -L name` reaches. The socket is recorded with the run. Background and daemon runs use the recorded socket, never the caller's.
13. **Daemon status wording.** The tmux line says `installed (<version>)` or `not installed`, and the herdr line is unchanged. Every multiplexer is always listed. Recovery waits only on multiplexers that restore their agents after a reboot, which means herdr.
14. **Every tmux run gets its own session**, even a run without a worktree.
15. **No stray windows.** The session's first window is used for the first agent, and later agents get new windows.
16. **An agent that exits leaves its shell.** The agent is typed into the window's shell, as with herdr.
17. **Messages name the multiplexer involved**, for example `tmux is not installed; …`. Runs on herdr read as they do today.
18. **The TUI's host.** If `$TMUX` is set, the TUI's host is tmux. Otherwise its host is herdr. Failing both, the TUI prints the shell command.
19. **The first prompt on tmux waits** for the agent to hold the pane's foreground, plus a short settle.
20. **Reused ids.** tmux starts its ids again after its server restarts. So wf tags each window with its run, and a window with another run's tag counts as gone.
21. **Notifications go to every attached tmux client.** With no client attached, nothing is shown.

Still pending, and not a design question: whether a live Claude Code and Pi accept a bracketed paste followed at once by Enter, and whether they want CR or LF. The owner runs or approves that check as part of the first tmux slice.

## Solution

### 1. A workflow picks its multiplexer

Choosing tmux takes one line in `workflow.rb`, next to `worktree`:

```
mux :tmux                    # the user's default tmux server
mux :tmux, socket: "agents"  # or the server `tmux -L agents` reaches
```

A run of that workflow opens its own tmux session. Each agent works in a window of that session, named after its role. Nothing about the workflow's steps changes. Since tmux has no agent status, a turn ends when the agent posts its result, or at the turn timeout. The runner warns once when the workflow has not chosen a timeout, as it does today for any multiplexer without status.

```
$ wf run fix "fix the off-by-one in the scrubber"
wf: run r-c41a started: workflow fix
wf: worktree .wf/worktrees/r-c41a (branch wf/r-c41a from main)
wf: dev launched in window dev of tmux session wf-example_notes-r-c41a
```

### 2. Everything follows the run's own multiplexer

Once a run has started, the multiplexer recorded in its log decides where it is cleaned, resumed, recovered and focused:
- `wf clean` closes the run's tmux windows. For a herdr run, it closes the herdr tabs.
- `wf resume` adopts the agent's window if it is still there, and otherwise reopens it with the log so far, as it already does for herdr.
- The daemon recovers a tmux run without waiting for herdr.
- Runs recorded before this cycle are herdr runs, and they read exactly as before.

### 3. The log and `wf show` speak of windows, not herdr tabs

New runs record the multiplexer and neutral window and pane ids. Old logs still read. `wf show` prints, for example:

```
session:  dev tmux window @3 pane %7 status -
```

### 4. The daemon reports every multiplexer

```
$ wf daemon status
daemon    running since 09:12 (wf 0.5.0)
herdr     up
tmux      installed (3.7b)
runs      2 live
  r-7a2e@acme/storefront   feedback   build_1   agent turn (dev)
  r-c41a@example/notes     fix        build_1   agent turn (dev)
```

The `--json` answer adds `"muxes": {"herdr": "up", "tmux": "installed (3.7b)"}` and keeps `"herdr": "up"`. After a crash, the daemon recovers herdr runs once herdr's server answers, and recovers tmux runs at once. tmux restores nothing after a reboot, so a tmux run's agent is reopened with the log so far.

### 5. The TUI inside tmux

When the TUI runs in a tmux pane:
- A new `waiting`, `asked` or `blocked` entry shows as a tmux message.
- `g` on the run view switches to the selected agent's window in the run's session.
- `n` and `y` start `wf run` or `wf resume` in a new tmux window.

Outside tmux:
- `g` on a tmux run prints the command that attaches to it.
- `n` and `y` use herdr as today, and print the shell command when herdr doesn't answer.

### Done when

1. A workflow with `mux :tmux` runs end to end with a real agent in tmux. That means a session per run, a window per role, the prompt delivered, and the result posted, with no herdr installed.
2. `wf clean`, `wf resume` and daemon recovery of a tmux run each use tmux, and the same commands on a herdr run use herdr, on a machine that has both.
3. A log written before this cycle still projects, shows, cleans and resumes as before.
4. `wf daemon status` shows one line per multiplexer, and its JSON has `muxes` and `herdr`.
5. Inside tmux, the TUI's notifications, `g`, `n` and `y` work on a tmux run.
6. `rake test` passes. A real-tmux smoke test passes on an isolated tmux server, and it skips when tmux is absent.

## Rabbit Holes

- **Agent status from tmux.** It is tempting to read the pane's screen and guess whether the agent is idle. That means parsing each agent's TUI, it breaks with every release, and the owner ruled it out. Liveness plus the posted result is the contract.
- **Restoring tmux after a reboot.** tmux-resurrect and similar plugins exist. wf does not drive them. A tmux run after a reboot reopens its agent with the log so far, which resume already does.
- **A plugin system for multiplexers.** One registry of built-in backends is enough. Third-party backends are a later question.
- **A machine-wide default or auto-detecting the multiplexer.** The owner decided the workflow chooses. Guessing from `$TMUX` would make the same workflow behave differently depending on where it was started.
- **Making the multiplexer optional now.** It is out of scope. Just don't add anything that assumes a run always has one beyond what is there today.
- **Rewriting old logs.** Readers accept both vocabularies. Nothing migrates the event files on disk.

## No Gos

- Does not report agent busy or idle state on tmux.
- Does not restore tmux sessions after a reboot.
- Does not add a machine-wide or per-project multiplexer setting, or detect one.
- Does not run agents without a multiplexer.
- Does not support multiplexers other than herdr and tmux (zellij, screen, wezterm).
- Does not change how herdr runs behave, apart from the neutral words in new events and output.
- Does not rewrite existing logs.
