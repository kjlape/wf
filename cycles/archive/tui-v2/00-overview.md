# Cycle: TUI v2, the owner's whole loop

Status: done (01–06 r-2d68, one unattended cycle run; 07 r-ed28). Written and closed 2026-11-18. Roadmap cycle 5 (`ROADMAP.md`). 07 found one shell left, marking a by-hand slice done, fixed by `tasks/04-checkpoint-done-exit.sh` (r-8860: the checkpoint's `done`).

## Goal

The owner works with wf from the TUI alone, from starting a run to cleaning it up. Cycles 3 and 4 made runs parallel and let agents ask, but dogfooding them on 2026-11-18 kept sending the owner back to a shell:

- **A TUI older than the code lies.** A `wf tui` started before parallel-runs 01 showed a live run as `stale`, and Enter on it only said why it could not be answered (`r-40a8`). Nothing told the owner to restart.
- **Long prompts cannot be read before answering.** The answer form shows the question as it fits. The gate step's prompt carries a diff of up to 200 lines, and the owner is told to read it before answering `merge`.
- **Blocked runs need a shell.** Enter on a `blocked` entry says `see wf show <run>`. `wf dismiss` and `wf clean` are shell commands, and every blocked run in this session ended with both.
- **Trust needs a shell.** After a `workflow.rb` change merges, the next `wf run` is refused until `wf trust <digest>`, and the TUI does not say so.
- **Runs start in a shell.** Every run in this session was started with `exe/wf run fix "..."` or a `tasks/*.sh` script.
- **The owner has to be watching.** Nothing tells the owner that something new needs them, and nothing takes them to the agent's tab when they want to see what it is doing.

The roadmap's other v2 items are cut from this cycle (decision F): reading only new log lines, cursor movement and paste in the text box, wide characters, and several state directories. None of them cost the owner anything in this session.

The cycle is complete when:
1. The TUI says when the code it runs is older than the code on disk, and restarts in place on a key.
2. Any prompt or blocked run's text can be read in full in the pager, including from the answer form, without losing what was typed.
3. A blocked run can be dismissed, and an ended run cleaned, from the TUI.
4. The TUI says when `workflow.rb` is not trusted, shows what changed, and trusts it on a key.
5. A run can be started from the TUI, and it keeps running after the TUI quits.
6. A new entry in the inbox raises a herdr notification, and the run view jumps to an agent's tab.
7. The owner has taken one change from start to cleaned without a shell.

## How the cycle runs

The same rules as `cycles/archive/tui-mvp/00-overview.md`, "How the cycle runs":
- one `wf run fix` per iteration, in order;
- touch only `lib/`, `test/`, `exe/` and the docs, never `workflow.rb` or `bin/` (if an iteration needs a gate change after all, the gate step asks the owner);
- test-first, with a commit per step;
- view logic stays pure and gem-free (`lib/wf/views/`, `lib/wf/tui/app.rb` and `frame.rb`); only the loop, `Input` and `Painter` do I/O;
- every TUI action goes through the same `Wf::Actions::*` code as its shell command, so the two cannot drift apart;
- set the iteration's `Status:` line when it is done, and record small choices in DECISIONS.

```sh
bin/cycle use tui-v2
bin/cycle run next     # one iteration, or:
bin/cycle run all      # every iteration in one unattended run (07 stops at an owner checkpoint)
```

After each iteration is delivered, the owner's TUI is out of date. Until 01 is delivered, restart it by hand. After that, it says so.

**AT rule:** AT-1 to AT-8 must pass unchanged. If an iteration finds it needs to change one, it stops and asks with `wf ask`.

## Iterations

| # | Iteration | Delivers |
|---|---|---|
| 01 | [out of date](01-out-of-date.md) | The TUI notices that `lib/` or `exe/` changed since it started, says so on the top line, and `R` restarts it in place |
| 02 | [read it all](02-read-it-all.md) | From the answer form, `ctrl-o` opens the prompt in the pager and Esc returns with the text kept; Enter on a blocked entry opens its text in the pager |
| 03 | [blocked runs](03-blocked-runs.md) | `d` dismisses a blocked run through `Actions::Dismiss`, with a note; `c` cleans an ended run, as `wf clean` does for one run |
| 04 | [trust](04-trust.md) | An untrusted `workflow.rb` shows on the top line; `t` shows its digest and last change in the pager, then trusts it |
| 05 | [start a run](05-start-a-run.md) | `n` opens a form: pick a workflow, type the request, ctrl-s; the run starts in its own herdr tab and outlives the TUI |
| 06 | [herdr](06-herdr.md) | A herdr notification for each new inbox entry; `g` on the run view focuses the agent's tab |
| 07 | [a day without a shell](07-a-day-without-a-shell.md) | The owner takes one change from start to cleaned in the TUI alone. A dogfood check, not a code change |

01 comes first, since every later iteration leaves the owner's TUI out of date. 02 to 06 are independent of each other. 07 needs all of them.

## Decisions for the owner

### A. How the TUI restarts (non-blocking)

- **A1 (recommended): it says so, and `R` restarts.** At start, the TUI records the newest modification time under `lib/` and of `exe/wf`. Each poll checks again, which is cheap. When anything is newer, the top line says `wf changed on disk; R restarts`. `R` restores the terminal and `exec`s the same command, so the owner keeps the tab, and the selection is lost.
- **A2: restart by itself.** Nothing to press, but the screen could restart under the owner while they type an answer. A1 could restart by itself only when no form is open, if the owner wants that later.

Owner:

### B. Where a run started from the TUI lives (non-blocking)

- **B1 (recommended): its own herdr tab.** `n` opens a tab in the repo's herdr workspace (the adapter's `launch`, labelled `wf run <workflow>`) running `exe/wf run <workflow> <request>`. The run outlives the TUI, its output is where the owner can look, and it is the same process as a run started by hand. Without herdr, the form says to start it in a shell and shows the command.
- **B2: a detached process with a log file** (`setsid`, output to `<state>/runner-logs/`). It works without herdr, but it is a second way to run the runner, and its output is a file nobody watches.

Owner:

### C. What trusting from the TUI shows first (non-blocking)

Recommendation: the digest, then `git log -p -1 -- workflow.rb` (the commit that last changed it, with its diff) in the pager. `t` from the pager trusts it through the same code as `wf trust`, with the commit's short sha as the trust record's note. The owner already read the change at the gate step when it merged, so this is a reminder, not a second review.

Owner:

### D. What cleaning from the TUI may do (non-blocking)

Recommendation: only what `wf clean` does for one run without `--force`. It removes an ended run's worktree, branch and tabs when nothing is lost, and otherwise says why it left the run alone (uncommitted changes, unmerged commits). `--force` stays a shell command. Dropping work should take more than one key.

Owner:

### E. Notifications (non-blocking)

Recommendation: one `herdr notification show "wf: <run> <kind>" --body "<first line>" --sound request` per new `waiting`, `asked` or `blocked` entry, only while a TUI runs, never twice for the same entry, and none for the entries already there when the TUI starts. Without herdr, there are none.

Owner:

### F. What is cut (non-blocking)

Recommendation: cut from this cycle reading only new log lines (polling the whole state directory each second is fine at today's size), cursor movement and paste in the text box (answers are short), wide characters, and several state directories. Each can come back as its own fix when it costs something.

Owner:
