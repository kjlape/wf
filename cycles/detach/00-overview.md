# Cycle: wf detach

Status: not started; waits on the owner's answers to the open questions below (Q1 to Q8). Written 2026-12-10. Pitch: `pitches/detach.md` (small batch, a few days). Drafted with the `draft-slices` skill; see "Departures" at the end.

## Goal

A run that a terminal holds can move into the daemon without ending: from any shell (`wf detach <run>`), from its own terminal (a key), and from the TUI (a key). The daemon carries it on from where it was. Nothing in the run starts over, a running script is never cut off, and the run's lock is never held by two runners.

The cycle is complete when:
1. `wf detach <run>` on a terminal run that is waiting on an agent turn, on the owner, or between steps moves it to the daemon. The terminal's process exits 0 and prints its line, `wf detach` prints the pitch's two lines, and the run goes on in the daemon to `done` (02, 03).
2. On a run in a script step, `wf detach` says it is waiting and names the step. The run moves when the script ends, and a second `wf detach` changes nothing (04).
3. The four refusals in the pitch (daemon not running, already in the daemon, stale, ended) each leave the run alone (01).
4. If the daemon can't take the run during the handover, the terminal's runner keeps it and says so (06).
5. `wf show` records that the run moved to the daemon, and when. It isn't recorded as a crash, as stale, or as a pause (02, 05).
6. A foreground run prints how to detach it when it starts (07). A key in its terminal detaches it, and Ctrl-C still ends it (08).
7. The TUI marks runs held by a terminal, and one key detaches such a run (09, 10).

## What is there today (the code this cycle builds on)

**How a foreground run runs and holds its lock**
- `CLI#run` (`lib/wf/cli.rb:201`) builds a `Runner` with `stop_check: Daemon::StopFlag.new(@env)` (`:234`) and runs `Runner#start` inside `Store#claim_run` (`:236`). `CLI#resume` (`:313`) does the same through `Store#hold_run` (`:333`) and `Runner#resume`.
- The lock is a `flock` on `runs/<run>/lock`, held for the whole block. The file holds `<pid> <run>` (`lib/wf/store.rb:213`–`223`). `Store#take_lock` waits out only the shared locks that liveness checks take, for up to 2 s (`:199`). `Store#live?` means "someone holds the lock" (`:72`). The lock is released only when the process leaves `Store#hold`.
- The runner never reads its stdin (no `stdin` in `lib/wf/runner.rb`, `lib/wf/executors/`). The terminal stays in cooked mode. Script steps run under `Open3.popen3(..., pgroup: true)` (`lib/wf/script_runner.rb:20`), so terminal signals such as Ctrl-C never reach a script. There are no signal traps in the runner (`grep trap lib`: only `lib/wf/daemon.rb:126`). SIGINT is `Interrupt`, which `Runner#conclude` turns into `run.ended{cause: error, reason: interrupted, rc: 130}` (`lib/wf/runner.rb:493`). SIGTERM and SIGHUP unwind past every rescue and leave the run stale (`test/runner_signal_test.rb`, DECISIONS "A mux that goes away").
- The runner already has a hook for "an outside request, read at safe points". `Runner#pause_if_stopping!` (`lib/wf/runner.rb:321`) is called at the step boundary (`perform_live`, `:273`), in the owner step's poll loop (`lib/wf/executors/human.rb:31`), and in `Executors::Agent#watch_turn` while an unanswered question is open (`lib/wf/executors/agent.rb:173`). It raises `Runner::Pause`, an `Exception` the workflow's Ruby can't rescue, and `conclude` turns that into `run.paused` and exit 75 (`:489`, `:708`). Cycle daemon D5 chose a file the runner reads (`Daemon::StopFlag`, `lib/wf/daemon/stop_flag.rb`) over a signal for this.
- `enter(DONE)` is not a boundary. A request that arrives during the last step lets the run end `done` (cycle daemon 06's decisions).

**How the daemon picks a run up (`wf resume --background`)**
- `CLI#resume_in_daemon` (`lib/wf/cli.rb:358`) runs `Resume.target` and `Resume.prepare` on the client side, then sends `{"op": "resume", "root", "dir", "run", "env": @env.slice(*Daemon::ENV_KEYS), "recover": false}` through `daemon_request` (`:300`), which refuses when the daemon's lock isn't held.
- The op (`lib/wf/daemon/ops/resume.rb`) writes the registry entry (`<d>/held/<key>.json`, `lib/wf/daemon/registry.rb`) before it spawns `wf resume <run>` (`lib/wf/daemon/spawner.rb`: `in: /dev/null`, its own process group, the request's env subset). It answers only once a new `run.started` is in the log, within `Children::WAIT` = 30 s (`lib/wf/daemon/children.rb:77`). A child that refuses puts the registry back as it was.
- The child takes the lock with `hold_run`, which doesn't wait. `Resume.prepare` refuses a live run: `run <run> is live: its runner is still running` (`lib/wf/resume.rb:27`). **So the daemon can take a run only after the terminal's runner has let go of the lock.**
- A resume carries the run on from wherever it was. An open agent turn is adopted in the same tab with no new prompt (`Runner#adopt_session`, `lib/wf/runner.rb:525`; `Adapter#await_agent`). An open owner step or question is waited on again (`Runner#perform_open`, `:247`). An open script step runs again from the start (`:258`). This is what makes detach cheap: in each of the pitch's cases the daemon's child only has to resume.
- The herdr pane and workspace a child's new tabs open in come from the request's env (`Daemon::ENV_KEYS`, `lib/wf/daemon/spawner.rb:10`). The terminal's runner has that env. A `wf detach` typed in another shell has its own.

**How a run is recorded as stale, interrupted, paused or ended**
- Stale: the projection says `running` and nobody holds the lock (`lib/wf/views/inbox.rb:44`, `lib/wf/views/runs.rb:25`, `lib/wf/views/run.rb:64`). Interrupted: `run.ended{reason: interrupted}`. Paused: `run.paused`, state `:paused` (`lib/wf/projection.rb:241`). Ended: `run.ended`.
- An event type the projection doesn't know is an anomaly (`lib/wf/projection.rb:332`), so a new event has to be listed there.
- `wf show`'s header counts `resumed: n×` from every `run.started{cause: "resume"}` (`lib/wf/views/run.rb:84`). Its event tail lists the last events by type and payload (`:198`).

**How run ids resolve**
- `wf show` / `wf status`: `CLI#resolve_run` → `Stores.locate` (`lib/wf/cli.rb:442`, `lib/wf/stores.rb:41`). A plain id is this project's, and `<run>@<project>` routes to a noted root.
- `wf resume`: a plain id goes to the local store. A qualified one goes through `Resume.target` (`lib/wf/resume.rb:45`), which also gives the directory the run started in.
- `wf daemon status` knows which live runs are the daemon's (the status op's `held`, `lib/wf/daemon/ops/status.rb`) and lists the rest as `in a terminal` (`lib/wf/views/daemon.rb:21`).

**The TUI**
- Inbox keys: up, down, Enter, `v`, `d`, `r`, `t`, `n`, `S`, `q`, and `R` when it's outdated (`lib/wf/tui/app.rb:115`). Runs list: Enter, `v`, `c`, `n`, Esc (`:134`). Run screen: Enter, `a`, `r` (resume a stale run), `d`, `c`, `g`, Esc (`:159`). Confirm: `y`, `n`, Esc (`:222`). Ctrl-C quits from anywhere.
- Enter on a stale or paused inbox entry sets `App::ConfirmResume` (`:207`). `y` sets `App::Resume`, which the loop hands to a lambda from `CLI#tui` (`resume:`, `paused:`; `lib/wf/cli.rb:651`, `lib/wf/tui.rb:116`). The result comes back as a notice.
- **The inbox lists only runs that need the owner**: waiting, asked, blocked, stale and paused (`lib/wf/views/inbox.rb:14`–`20`, `:43`). A live run mid-agent-turn or in a script has no inbox row. Every run is in the runs list (`r`, `Views::Runs`), where a live run's state is `running`.
- Markers on rows today are a kind word in the head column (`stale    r-x  step`) and bracketed tags in the detail (`[read-only]`, `[<who decided>]`; `lib/wf/tui/frame.rb:305`–`338`). Footer bars are in `lib/wf/tui/buttons.rb`.

## Open questions for the owner

The slices that depend on each question say so in their Status line, and carry a visible `[[OWNER Qn]]` placeholder where the answer goes. Recommendations are mine. None of them is decided.

### Q1. How `wf detach` reaches the terminal's runner (blocks 02)

- **A. A per-run request file the runner reads, like the stop flag (recommended).** `wf detach` writes a small JSON request in the run's directory, such as `runs/<run>/detach.json` with `{id, at, by, via, pid}`. The runner gets a `detach_check:` beside `stop_check:` and reads it where it already reads `stop_check` (the boundary, the owner-step loop, and in 03 every poll of `watch_turn`).
  - For: it's the shape cycle daemon D5 chose and tested (`Daemon::StopFlag`, `Runner#pause_if_stopping!`), and it needs no processes in tests. It carries who, how and when, for the history event. It survives the caller exiting, and an older runner just ignores it.
  - Against: it takes up to one `poll_interval` (1 s) to notice. The file has to be scoped to the runner it was meant for (its `pid`) and removed by the handover, so it can't detach a later `wf resume` of the same run in a terminal.
- **B. A signal (such as SIGUSR1) to the pid in the run's lock file**, as `Daemon::Kill` reads it (`lib/wf/daemon/kill.rb:23`). A trap in `CLI#run`/`#resume` sets a flag that the same safe points read.
  - For: it's instant, leaves no file, and the kernel refuses another user's runner (EPERM).
  - Against: it carries no data. A runner started by a wf from before this cycle has no trap, and SIGUSR1's default action kills it, leaving the run stale: the crash the pitch wants to stop recording. So `wf detach` would have to refuse by `run.started.runner_version` first. It also needs real processes in tests (the `test/runner_signal_test.rb` pattern).
- **C. Through the daemon.** `wf detach` sends a new `{"op": "detach"}` over `daemon.sock`, and the daemon reaches the runner by A or B and drives the take-over.
  - For: one coordinator, and the TUI already talks to the daemon (`Daemon::Client`).
  - Against: it still needs A or B underneath, and the daemon would be coordinating a process it didn't spawn. The env for the new child should come from the terminal's runner, which the daemon doesn't have.

### Q2. How the handover is acknowledged, so the lock is never held by two runners or by nobody (blocks 02, shapes 06)

- **A. The runner lets go, then asks the daemon (recommended).** At a safe point the runner records the move (Q3), leaves `Store#hold`, and sends the existing `resume` op with its own `Daemon::ENV_KEYS` env. The op's answer (a new `run.started{cause: resume}` from the daemon's child) is the agreement. Only then does it print its line and exit 0.
  - Two holders are impossible, since flock and `Resume.prepare`'s live check stand in the way. Nobody holds the lock only while the child spawns, about a second. The op writes its registry entry before it spawns, so a daemon crash in that window is recovered at the daemon's next start.
  - If the daemon refuses, the runner takes the lock back and carries on (slice 06).
  - For: the resume op and its child are reused unchanged.
  - Against: the lock is briefly held by nobody. Keeping the run on refusal means taking the lock again and resuming in the same process, which reshapes `CLI#run`'s `claim_run` block.
- **B. The daemon queues on the lock.** A `resume` op flag (`"handover": true`) spawns `wf resume <run> --handover`. That child skips the live check and waits, bounded, for the lock. The daemon answers once the child is waiting, and the runner then exits.
  - For: no moment with nobody queued. A refusal comes before the runner lets go, so keeping the run is trivial.
  - Against: it needs `hold_run(wait:)`, a second kind of answer in `Children#launch` (it waits for `run.started` today, which can't come while the terminal holds the lock), and an escape from `Resume.prepare`'s live check. If the child dies after the terminal exited, the run is stale until the daemon next starts. About +60 LOC on 02, which then has to be split.
- **C. Hand over the lock itself.** The runner sends the lock file's descriptor over `daemon.sock` (`UNIXSocket#send_io`). flock belongs to the open file description, so the lock is held throughout, and the child inherits it.
  - For: truly atomic.
  - Against: the most new code (Store, Client, Server, Spawner, and the lock file's `<pid>` rewritten), and the hardest to test.

### Q3. The history event: its name, who writes it, and what `wf show` says (blocks 02, 05)

- **Event:**
  - **A. A new runner event, `run.detached` (recommended)**, with a payload such as `{"by": "owner", "via": "command" | "key" | "tui", "step": <open step>, "waiting": null | "agent" | "owner" | "question"}`. The terminal's runner writes it under its lock just before it lets go. The daemon's child then writes the usual `run.started{cause: "resume"}`. The projection lists it as changing no state.
  - **B.** The daemon's child writes it as the first event of its resume, as `run.recovered` is (`lib/wf/runner.rb:189`), through an internal `wf resume --detached` flag. It's only recorded if the daemon really took the run, but nothing marks the gap between.
  - **C.** Reuse `run.paused` + `run.resumed`. No projection work, but the history says "paused", which the pitch rules out, and the inbox briefly shows a paused row.
- **`wf show`:** a header line, such as `detached: 2026-12-10 14:02 to the daemon (from a terminal, at build_1)` (05), and whether `resumed: n×` keeps counting a detach's `run.started{cause: resume}` as a resume. I recommend not counting it, since `resumed` reads as "after its runner died".
- Exact wording: `[[OWNER Q3]]`.

### Q4. The detach key in the run's own terminal, and the terminal setup it needs (blocks 08)

Today the runner never reads stdin and leaves the terminal cooked.

- **A. Ctrl-\ (SIGQUIT), trapped (recommended).** The terminal driver turns the key into a signal, so it needs no raw mode or reader thread, and it works whatever else is going on.
  - It reaches only the runner's process group: scripts have their own group, agents are in herdr tabs, and the installed shim `exec`s Ruby (`lib/wf/install.rb:100`), so nothing else in the group dies.
  - Today Ctrl-\ is in effect the "trick" (an untrapped SIGQUIT leaves the run stale), so giving it a clean meaning fits.
  - Against: Ctrl-\ means "quit with a core dump" elsewhere. A runner from before this cycle still dies on it.
- **B. A plain key (such as `d`) read in cbreak mode.** A reader thread on `$stdin.raw(intr: true)` while `$stdin.tty?`.
  - Probed 2026-12-10 in a pty with this repo's Ruby (4.0.6, io-console 0.8.2): `raw(intr: true)` keeps ISIG, so Ctrl-C still raises `Interrupt` (the trap ran and the child exited 3), and output newlines still come out as CRLF.
  - Against: the terminal mode has to be restored on every way out, and `kill -9` leaves the terminal raw. It only works for a foreground job on a tty (a background job reading the tty gets SIGTTIN), and it swallows anything typed.
- **C. A line command (`d` then Enter) in cooked mode.** No terminal setup, but two keys, and the echo lands among the log lines.
- The key: `[[OWNER Q4]]`. The hint line (07) names it once it's chosen.

### Q5. The TUI: where the "held by a terminal" marker shows, how it looks, and the key (blocks 09, 10)

- **Where:** the pitch says "its row in the inbox", but the inbox has no row for a live run unless it's waiting or asked (see above). The options:
  - **A.** The runs list (`r`), where every live run has a row, plus the run screen's header (`v`).
  - **B.** Also the inbox's waiting and asked rows of terminal-held runs.
  - **C.** Add a new inbox kind that lists every terminal-held run.
  - I recommend A + B. C changes what the inbox means ("needs the owner").
- **Look:** a bracketed tag in the detail, as `[read-only]` is: `[in a terminal]`, which is the words `wf daemon status` already uses (`lib/wf/views/daemon.rb:21`). Or a state word in the runs list, `running (terminal)`. I recommend `[in a terminal]`.
- **Key:** free in the inbox, runs list and run screen alike: `D`, `b`, `h`, `m`, `x`, among others (`d` is dismiss in the inbox and run screen, `r` is runs or resume, `S` is stop). Should it ask `detach r-x to the daemon? (y/n)` first, as resume does? I recommend yes, through a `ConfirmResume`-like confirm. Key and wording: `[[OWNER Q5]]`.

### Q6. What `wf detach` does while it waits (shapes 02, 04)

- Immediate cases: `wf detach` waits for the handover (bounded; the resume op itself waits up to 30 s) and then prints the pitch's two lines. Recommended. The alternative is to return once it has asked.
- Script running: return at once with the pitch's "it moves to the daemon when the script ends" line, exit 0 (recommended), or block until the move.
- The order of the refusals when more than one applies: the run's own state (ended, stale, in the daemon) first, then "the daemon is not running". Recommended, because the pitch's "daemon not running" example is a live run.

### Q7. Refusals the pitch's No Gos imply but doesn't word (shapes 01)

Wording for: a run held by another user's runner, a run held on another host (the latest `run.started.host` isn't this host), a run whose runner is a wf from before detach (`run.started.runner_version`), a paused run (`wf daemon resume <run>`), and a stopping daemon (`wf daemon stop` under way). 01 writes placeholders, `[[OWNER Q7]]`, in the pitch's style.

### Q8. A `skill/wf-migrate` note, and docs (shapes the release, not a slice)

Detach changes no workflow DSL, no script contract and nothing an agent is told, so I recommend **no wf-migrate note**. The things that should change are the README (`wf detach` in the commands, the TUI keys table, and the cleanup paragraph at README.md:161, which lists what hasn't ended a run: a detach hasn't either) and `CLI::USAGE`. The owner decides whether `wf-onboard` should mention it.

## Slices

| # | Slice | Job (actor: observation) | Depends on | Waits on owner | Size | Files touched |
|---|---|---|---|---|---|---|
| 01 | [wf detach refuses runs it cannot move](01-wf-detach-refuses-runs-it-cannot-move.md) | owner: the refusal lines, run untouched | none | Q7 (wording only) | S ~95 | new `lib/wf/detach.rb`; `lib/wf/cli.rb` (dispatch, USAGE) |
| 02 | [a run waiting on the owner moves to the daemon](02-a-run-waiting-on-the-owner-moves-to-the-daemon.md) | owner: both lines, the run goes on in the daemon | 01 | Q1, Q2, Q3, Q6 | M ~195 | new request file (Q1); `lib/wf/runner.rb`, `lib/wf/executors/human.rb`, `lib/wf/projection.rb`, `lib/wf/detach.rb`, `lib/wf/cli.rb` |
| 03 | [a run mid agent turn moves to the daemon](03-a-run-mid-agent-turn-moves-to-the-daemon.md) | owner: the agent keeps working, the daemon adopts its tab | 02 | none beyond 02's | S ~40 | `lib/wf/executors/agent.rb` |
| 04 | [detach waits for a running script](04-detach-waits-for-a-running-script.md) | owner: "running a script (...)" line, the move after the script | 02 | Q6 | S ~45 | `lib/wf/detach.rb` |
| 05 | [wf show says the run moved to the daemon](05-wf-show-says-the-run-moved-to-the-daemon.md) | owner: a header line in `wf show` | 02 | Q3 (wording) | S ~35 | `lib/wf/views/run.rb` |
| 06 | [the runner keeps a run the daemon cannot take](06-the-runner-keeps-a-run-the-daemon-cannot-take.md) | owner: "kept in this terminal" line, run still live | 02 | Q2 | S ~80 | `lib/wf/runner.rb` (handover), `lib/wf/cli.rb` (`run`, `resume`) |
| 07 | [the run says how to detach it](07-the-run-says-how-to-detach-it.md) | owner: the start-up hint line | 02 | none (Q4 extends it in 08) | S ~30 | `lib/wf/runner.rb` (`start`, `resume` lines), `lib/wf/cli.rb` |
| 08 | [a key in the run's terminal detaches it](08-a-key-in-the-runs-terminal-detaches-it.md) | owner: key pressed, terminal freed | 02, 07 | Q4 | S ~60 (A) to ~90 (B) | new `lib/wf/detach_key.rb`; `lib/wf/cli.rb` (`run`, `resume`), `lib/wf/runner.rb` (hint text) |
| 09 | [the TUI marks runs held by a terminal](09-the-tui-marks-runs-held-by-a-terminal.md) | owner: `[in a terminal]` on rows | none | Q5 | S ~90 | `lib/wf/views/{runs,inbox,run}.rb`, `lib/wf/tui/frame.rb`, `lib/wf/tui.rb`, `lib/wf/cli.rb` (`tui`) |
| 10 | [a TUI key detaches a run](10-a-tui-key-detaches-a-run.md) | owner: key, confirm, notice | 02, 09 | Q5 | M ~105 | `lib/wf/tui/{app,buttons,frame}.rb`, `lib/wf/tui.rb`, `lib/wf/cli.rb` (`tui`) |

Sizes are non-test LOC, bottom-up × 1.5 (see Calibration). 02's estimate assumes Q1 A and Q2 A. Q2 B adds about 60, and 02 would then split its daemon side into a slice of its own before 02.

### What can run at once

| Wave | Slices, in parallel | Why they don't collide |
|---|---|---|
| 0 | 01, 09 | 01: new `lib/wf/detach.rb`, `cli.rb` dispatch. 09: views, `tui/frame.rb`, `tui.rb`, `cli.rb#tui`. Both touch `cli.rb`, in different methods (USAGE and `call` vs `tui`) |
| 1 | 02 | the handover itself. Everything after it needs it |
| 2 | 03, 04, 05, 06, 07 | 03: `executors/agent.rb`. 04: `detach.rb`. 05: `views/run.rb`. 06: `runner.rb`'s handover and `cli.rb#run`/`#resume` around the hold. 07: `runner.rb#start`/`#resume`'s first lines. 06 and 07 share `runner.rb` and `cli.rb` in different methods, so the second to merge rebases |
| 3 | 08, 10 | 08: new `detach_key.rb`, `cli.rb#run`/`#resume`. 10: TUI files and `cli.rb#tui` |

Critical path: 01 → 02 → 06 (the safety property), with 03 the most-used case. 09 is off the path and can start at once once Q5 is answered.

## Done check (pitch) → slices

| Pitch section | Delivered by | Proven where |
|---|---|---|
| 1. `wf detach <run>`, ids resolve as `wf show` / `wf resume` | 01, 02 | `test/detach_test.rb` (01's refusals, 02's handover with the daemon in a thread and a real child, as `test/daemon_background_test.rb` does) |
| 2. Hint line, detach key, Ctrl-C unchanged | 07, 08 | `test/detach_key_test.rb`, the existing Ctrl-C tests unchanged |
| 3. TUI marker and key | 09, 10 | `test/tui_detach_test.rb` |
| 4. Waiting on an agent or the owner: at once. Script: after it. Between steps: at the boundary. History records it | 02, 03, 04, 05 | 02 to 05's tests |
| 5. Refusals that leave the run alone. The daemon can't take it: the runner keeps it | 01, 06 | 01 and 06's tests |

## Prerequisites

| Prerequisite | Needed by | Delivered by | Status |
|---|---|---|---|
| The daemon's `resume` op and child (cycle daemon 05) | 02 | none | present (`lib/wf/daemon/ops/resume.rb`) |
| Resume adopts an open agent tab and waits on an open owner step or question (cycles resume 02, 03; daemon 04, 06) | 02, 03 | none | present (`lib/wf/runner.rb:247`, `:525`) |
| `io/console`'s `raw(intr: true)` (only if Q4 B) | 08 | none | present: io-console 0.8.2 on Ruby 4.0.6, probed in a pty 2026-12-10 (ISIG kept, CRLF output kept) |
| `UNIXSocket#send_io` (only if Q2 C) | 02 | none | Ruby stdlib, not probed |

No new gems, no new config keys.

## Calibration

`team norm: not established`. There are no PRs (`gh pr list --state merged` returns none). Work lands by `bin/deliver` or by merging a cycle branch, as cycles daemon and resume recorded. The last 15 non-merge commits touching `lib/` changed 2 to 63 lines there (median 11, p75 34). So sizes are bottom-up × 1.5, given as S (≤ 100) or M (≤ 200). Recompute after 01 to 03 land, and re-estimate 08 and 10 if those ran over.

## Risks

| Risk | Affects | Mitigation |
|---|---|---|
| A stale request (Q1 A) detaches a later terminal `wf resume` of the same run | 02 | the request names the runner's pid. The handover removes it, and a runner ignores a request for another pid |
| A run started by an older wf can't be detached, and under Q1 B or Q4 A it dies | 01, 02, 08 | 01 refuses by `run.started.runner_version` (wording in Q7) |
| The new child opens new tabs in the wrong herdr workspace when the env comes from `wf detach`'s shell | 02 | the runner sends its own `Daemon::ENV_KEYS` env (Q1 A, Q2 A) |
| The daemon stops while a handover is under way | 02, 06 | `wf detach` refuses while stopping (01). The resume op refuses while stopping, and the runner keeps the run (06) |
| A request that arrives during the last step is lost because the run ends | 02 | as with pause: `enter(DONE)` isn't a boundary. `wf detach` then reports `has ended` |
| Detaching mid-launch (between `turn.started` and `send_text`) would leave a prompt recorded but never typed | 03 | 03 checks only inside `watch_turn`'s loop, after the prompt is sent. `wait_ready` and `settle` don't check |
| Tests reaching the owner's real daemon or systemd | all | every test sets `XDG_STATE_HOME` to a temp dir and runs the daemon in a thread (the daemon cycle's rule). Nothing calls `systemctl` |

## Ship checkpoints (not slices)

- After 03: the owner detaches a real `wf run fix` mid agent turn from an SSH terminal and watches it deliver from the daemon (`wf show`, TUI).
- After 08 and 10: the owner tries the terminal key and the TUI key once each on a herdr-tab run the TUI started while the daemon was down. That's the pitch's last problem case.

## Slice audit

- **Minimal:** every slice traces to a pitch section (table above). Left out: `wf attach`, a Ctrl-C change, moving a running script, job control, starting the daemon (No Gos and Rabbit Holes). 05 (the `wf show` header) is separate from 02 because 02's event already shows in the event tail. The header line is presentation that waits on Q3's wording.
- **Sufficient:** each slice names its files and the slice it builds on. Call sites touched: `Runner.new` gets a `detach_check:` (Q1 A) only from `CLI#run` and `CLI#resume` (02). The test constructors keep the nil default, as with `stop_check:`. `Runner#pause_if_stopping!`'s three callers get a sibling check (02: boundary and owner loop; 03: `watch_turn`). `Resume.prepare` is unchanged under Q2 A. The `resume` op is unchanged under Q2 A.
- **No duplication:** one detach entry point (`Wf::Detach`, 01) is used by the CLI (01, 02), the terminal key (08, in process) and the TUI (10).
- **Right-sized:** every slice is ≤ 200 by estimate. 02 sits at the breakpoint under the recommended answers. If it runs over, the acknowledgement wait in `wf detach` moves to 04.
- **Floor:** 05 and 07 are small. Each is something the owner would miss (the history line, the discoverability the pitch's section 2 is about), each is in a different file from its neighbour, and each can be dropped or reordered on its own.

## Departures from the draft-slices procedure

- **Layout and format:** `cycles/detach/`, not `slices/detach/`. This repository's cycles live under `cycles/`, and `bin/cycle` reads that layout and the `Status:` lines (as in `cycles/archive/daemon/00-overview.md`). Slice files follow the repository's format with the skill's Job, size, axis and dependencies added. A slice whose Status mentions the owner makes `bin/cycle pick` ask the owner.
- **Parallel waves:** the skill sequences slices strictly. The repository's cycles list waves of disjoint slices, so this one does too.
- **No product review:** there is no `pitches/.reviews/detach.md`, and `stress-test-pitch` has not been run. Planning was asked for by the developer. That's recorded here as an exception, not as a passing review or an approved bet.
- **Design decisions left open:** the developer asked that no product, UX or significant design decision be made here. So the overview has no "Decisions" section like the daemon cycle's. It has open questions with recommendations, and the slices carry `[[OWNER Qn]]` placeholders.
- **Calibration:** no PRs (above). Sizes are bottom-up × 1.5.
