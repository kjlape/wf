# Cycle: wf detach

Status: done (10 slices, all done, and two review rounds; the ship checkpoints, real runs on the owner's machine, were not reported at release and were approved by the owner on 2026-12-17 from days of real use; archived 2026-12-11). Written 2026-12-10. Pitch: `pitches/detach.md` (small batch, a few days). Drafted with the `draft-slices` skill; see "Departures" at the end.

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

## Decisions (owner-decided, 2026-12-10)

The owner answered the open questions Q1 to Q8 of the first draft. The slices carry the decided behavior; the numbers are kept so the slices can point here.

### Q1. How `wf detach` reaches the terminal's runner: a signal

- `wf detach` sends **SIGUSR1** to the runner's pid, read from the run's lock file as `Daemon::Kill` reads it (`lib/wf/daemon/kill.rb:23`). No request file.
- **A runner says it can be detached.** A runner from an older wf has no handler, and SIGUSR1 would kill it and leave the run stale. So a runner that traps the signal advertises it: `Store#hold` writes a third field in the lock file, `<pid> <run> detach` (readers today take only the first field). `wf detach` reads the pid and the field together and refuses a runner without the field (Q7's "older wf" line, with the version from the latest `run.started.runner_version`). It never signals a runner that doesn't advertise.
- **Only a terminal's runner advertises and is signalled (review round).** A daemon child's lock has no `detach` field; it still traps SIGUSR1, to do nothing, since the default action would kill it. `wf detach` signals only the pid its checks passed, and checks again when another process holds the lock by then. A second `wf detach` while the first hands the run over says `wf: r-x left its terminal, but the daemon has not started it yet; check wf show r-x`, or `already in the daemon`.
- **The trap only sets a flag.** The runner acts on the flag at the safe points that read the stop flag: `Runner#pause_if_stopping!`'s callers (the step boundary in `perform_live`, the owner step's poll loop in `Executors::Human`, and `Executors::Agent#watch_turn`). A stop request wins over a detach.
- **One signal per route, two routes (owner-decided).** `wf detach` sends SIGUSR1 (`via: "command"`). Ctrl-\ in the run's own terminal is SIGQUIT (`via: "key"`, slice 08). There is no SIGUSR2: the TUI's `D` key, after its confirm, shells out to `wf detach <run>` (slice 10), so a TUI detach is recorded as `via: "command"`. Runners trap SIGUSR1 and SIGQUIT; the `detach` field advertises the SIGUSR1 handler. `by` is always `"owner"`.

### Q2. The handover: release, then resume

The runner records the move (Q3), leaves `Store#hold`, and sends the daemon's existing `resume` op with its own `Daemon::ENV_KEYS` env (and an empty `TMUX_TMPDIR` when it has none, so that the daemon's own does not send the child to another tmux server) and the run's root and `run.started.dir`. The daemon's `run.started{cause: resume}` (the op's `ok`) is the agreement; then the runner prints its line and exits 0. Two holders are impossible (flock and `Resume.prepare`'s live check); nobody holds the lock only while the child spawns, and the op writes its registry entry before it spawns. If the daemon refuses or doesn't answer, the runner takes the lock back, carries on, and says `wf: the daemon could not take r-x (<error>); r-x stays in this terminal` (slice 06; owner-approved wording). `Resume.prepare` and the `resume` op are unchanged.

Taking the run back does not depend on `wf resume`'s checks (review round): where they would refuse (the source no longer trusted, the owner's key gone, git failing, the mux down), the runner goes on with what it already has loaded. It can't keep a run that ended meanwhile, that another runner took, or whose log it can't read or write.

A daemon still running from an older wf needs no restart (owner-decided 2026-12-10). It doesn't mark its children as its own (`WF_DAEMON_CHILD`), so `wf run` and `wf resume` also take themselves for the daemon's child when their parent process is the running daemon. What a run starts (a script's or an agent's `wf run`) is still a terminal's run.

A detached run doesn't keep its terminal's environment (owner-decided 2026-12-10: documented, not changed). What starts after the move gets only the daemon's, plus the terminal's `Daemon::ENV_KEYS`, so `SSH_AUTH_SOCK` or an exported API key may be missing, as with `wf resume --background`. The README says so.

### Q3. The history event and `wf show`

- A new runner event, `run.detached{by, via: "command" | "key", step, waiting: null | "agent" | "owner" | "question"}`, written by the terminal's runner under its lock just before it lets go. The projection lists it as changing no state.
- `wf show`'s header gets `detached: <when> to the daemon (via wf detach)` or `detached: <when> to the daemon (via Ctrl-\)`, naming the route (owner-approved wording). A TUI detach goes through `wf detach`, so it reads `via wf detach`.
- A detach is not counted in `resumed: n×`.
- `run.started` records `holder: "terminal" | "daemon"`, the kind of process that took the run (review round). A `run.started` after a `run.detached` is a move to the daemon unless its holder is a terminal: another `wf resume` that took the run in the handover's window is a resume, which `wf show` counts (`resumed: 1×`; owner-confirmed 2026-12-10), and the terminal and `wf detach` say `wf: r-x is now held by another runner`. A log without `holder` reads as before.

### Q4. The key in the run's own terminal: Ctrl-\

Ctrl-\, by trapping SIGQUIT in a terminal runner. No raw mode and no reader thread; the terminal stays cooked. Ctrl-C keeps its meaning. The terminal sends SIGQUIT to the runner's whole process group, so the herdr, tmux, ps and git calls the runner makes ignore it; they stay in the group, so Ctrl-C still reaches them and git can still prompt at the terminal (`lib/wf/subprocess.rb`).

Ctrl-C during a handover finishes the handover first (owner-decided, review round). If the daemon takes the run, it goes on there and the terminal prints its usual detached line. If the daemon refuses or doesn't answer, the runner takes the run back and ends it `interrupted`. Pressing it again changes nothing, except that it cuts the run's cleanup short, as ever.

- The first Ctrl-C prints one line at once, `wf: waiting for the daemon to answer about r-x; then r-x ends or stays in the daemon`; later ones print nothing (owner-decided 2026-12-10). One pressed first after the daemon has answered prints nothing.
- When the daemon then refuses, the terminal prints `wf: the daemon could not take r-x (<error>)`, without `; r-x stays in this terminal`, and then the usual interrupted line (owner-decided 2026-12-10). Without a Ctrl-C the line is unchanged (Q2).

Where Ctrl-\ isn't trapped (stdin isn't a tty), the start-up and resumed lines leave the key out: `wf detach r-x moves it to the daemon` (owner-approved wording, review round).

### Q5. The TUI: marker and key

- The marker `[in a terminal]` goes on the runs list (`r`), the run screen's header (`v`), and the inbox's waiting and asked rows of terminal-held runs. There is no new inbox kind.
- The key is `D`. It asks `detach r-x to the daemon? (y/n)` first, the way resume confirms, and on `y` runs `wf detach <run>`.

### Q6. What `wf detach` does while it waits

- Immediate cases (waiting on an agent, on the owner, between steps): `wf detach` waits up to about 30 s for the daemon to take the run, then prints the pitch's two lines. Out of time before the runner has let go: `wf: r-x's runner did not hand it to the daemon within 30 s; it moves at its next safe point`. Out of time after: `wf: r-x left its terminal, but the daemon has not started it yet; check wf show r-x` (owner-approved wording, review round).
- A script running: it returns at once, exit 0, with the "moves to the daemon when the script ends" line.
- Ctrl-C while it waits stops only the waiting (owner-decided 2026-12-10): it prints `wf: stopped waiting; r-x still moves to the daemon when it can` to stderr and exits 130. Before the runner has been asked, it exits 130 and prints nothing.
- When several refusals apply, the run's own state is reported before "the daemon is not running".

### Q7. Refusal wording (approved)

- paused: `wf: r-x is paused; wf resume r-x --background`
- another host: `wf: r-x is held by a runner on <host>; detach it there`
- another user: `wf: r-x is held by another user's runner`
- older wf: `wf: r-x's runner is from wf <ver>, before detach; it can't be detached`
- daemon stopping: `wf: the daemon is stopping; try again once it's running`

### Q8. Docs, and no migration note

- No `skill/wf-migrate` note: detach changes no workflow DSL, script contract or agent instructions. `wf-onboard` is unchanged.
- `wf detach` is documented in `CLI::USAGE` by slice 01, and in the README by slice 10 (the last slice): the command, the start-up hint and Ctrl-\, the TUI's `D` key and `[in a terminal]` marker, and the cleanup paragraph (README.md:161), which gains "a detach" among the things that have not ended a run.

## Slices

| # | Slice | Job (actor: observation) | Depends on | Decisions | Size | Files touched |
|---|---|---|---|---|---|---|
| 01 | [wf detach refuses runs it cannot move](01-wf-detach-refuses-runs-it-cannot-move.md) | owner: the refusal lines, run untouched | none | Q1 (the advertised field), Q6, Q7, Q8 | S ~95 | new `lib/wf/detach.rb`; `lib/wf/cli.rb` (dispatch, USAGE) |
| 02 | [a run waiting on the owner moves to the daemon](02-a-run-waiting-on-the-owner-moves-to-the-daemon.md) | owner: both lines, the run goes on in the daemon | 01 | Q1, Q2, Q3, Q6 | M ~195 | new `lib/wf/detach_signal.rb` (the traps and the flag); `lib/wf/store.rb` (the lock's `detach` field); `lib/wf/runner.rb`, `lib/wf/executors/human.rb`, `lib/wf/projection.rb`, `lib/wf/detach.rb`, `lib/wf/cli.rb` |
| 03 | [a run mid agent turn moves to the daemon](03-a-run-mid-agent-turn-moves-to-the-daemon.md) | owner: the agent keeps working, the daemon adopts its tab | 02 | Q1 (`watch_turn` reads the flag) | S ~40 | `lib/wf/executors/agent.rb` |
| 04 | [detach waits for a running script](04-detach-waits-for-a-running-script.md) | owner: "running a script (...)" line, the move after the script | 02 | Q6 | S ~45 | `lib/wf/detach.rb` |
| 05 | [wf show says the run moved to the daemon](05-wf-show-says-the-run-moved-to-the-daemon.md) | owner: a header line in `wf show` | 02 | Q3 | S ~35 | `lib/wf/views/run.rb` |
| 06 | [the runner keeps a run the daemon cannot take](06-the-runner-keeps-a-run-the-daemon-cannot-take.md) | owner: "kept in this terminal" line, run still live | 02 | Q2 | S ~80 | `lib/wf/runner.rb` (handover), `lib/wf/cli.rb` (`run`, `resume`) |
| 07 | [the run says how to detach it](07-the-run-says-how-to-detach-it.md) | owner: the start-up hint line | 02 | none (08 adds the key) | S ~30 | `lib/wf/runner.rb` (`start`, `resume` lines), `lib/wf/cli.rb` |
| 08 | [a key in the run's terminal detaches it](08-a-key-in-the-runs-terminal-detaches-it.md) | owner: key pressed, terminal freed | 02, 07 | Q4 | S ~60 | `lib/wf/detach_signal.rb` (the SIGQUIT trap); `lib/wf/cli.rb` (`run`, `resume`), `lib/wf/runner.rb` (hint text) |
| 09 | [the TUI marks runs held by a terminal](09-the-tui-marks-runs-held-by-a-terminal.md) | owner: `[in a terminal]` on rows | none | Q5 | S ~90 | `lib/wf/views/{runs,inbox,run}.rb`, `lib/wf/tui/frame.rb`, `lib/wf/tui.rb`, `lib/wf/cli.rb` (`tui`) |
| 10 | [a TUI key detaches a run](10-a-tui-key-detaches-a-run.md) | owner: key, confirm, notice | 02, 09 | Q1, Q5, Q8 | S ~90 | `lib/wf/tui/{app,buttons,frame}.rb`, `lib/wf/tui.rb`, `lib/wf/cli.rb` (`tui`: run `wf detach`); `README.md` (docs, not counted) |

Sizes are non-test LOC, bottom-up × 1.5 (see Calibration). 02's estimate is for the decided signal (Q1) and release-then-resume handover (Q2); the signal drops the request file but adds the lock's `detach` field and tests that spawn real runner processes.

### What can run at once

| Wave | Slices, in parallel | Why they don't collide |
|---|---|---|
| 0 | 01, 09 | 01: new `lib/wf/detach.rb`, `cli.rb` dispatch. 09: views, `tui/frame.rb`, `tui.rb`, `cli.rb#tui`. Both touch `cli.rb`, in different methods (USAGE and `call` vs `tui`) |
| 1 | 02 | the handover itself. Everything after it needs it |
| 2 | 03, 04, 05, 06, 07 | 03: `executors/agent.rb`. 04: `detach.rb`. 05: `views/run.rb`. 06: `runner.rb`'s handover and `cli.rb#run`/`#resume` around the hold. 07: `runner.rb#start`/`#resume`'s first lines. 06 and 07 share `runner.rb` and `cli.rb` in different methods, so the second to merge rebases |
| 3 | 08, 10 | 08: `detach_signal.rb`'s SIGQUIT trap, `cli.rb#run`/`#resume`. 10: TUI files and `cli.rb#tui` |

Critical path: 01 → 02 → 06 (the safety property), with 03 the most-used case. 09 is off the path and can start at once.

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
| `Signal.trap` for SIGUSR1 and SIGQUIT in the runner's process | 02, 08 | none | Ruby core; the trap pattern is `lib/wf/daemon.rb:126`, and `test/runner_signal_test.rb` signals spawned runners |

No new gems, no new config keys.

## Calibration

`team norm: not established`. There are no PRs (`gh pr list --state merged` returns none). Work lands by `bin/deliver` or by merging a cycle branch, as cycles daemon and resume recorded. The last 15 non-merge commits touching `lib/` changed 2 to 63 lines there (median 11, p75 34). So sizes are bottom-up × 1.5, given as S (≤ 100) or M (≤ 200). Recompute after 01 to 03 land, and re-estimate 08 and 10 if those ran over.

## Risks

| Risk | Affects | Mitigation |
|---|---|---|
| The signal reaches the wrong process: the lock-file pid is stale or reused | 01, 02 | `wf detach` signals only while the lock is held (`Store#live?`), reads the pid and the `detach` field from the same lock file, and refuses another user's pid first. The kernel refuses another user's process (EPERM) as well |
| A runner from an older wf has no trap, so SIGUSR1 or Ctrl-\ kills it and leaves it stale | 01, 02, 08 | `wf detach` signals only a runner whose lock has the `detach` field, and refuses the rest (Q7's older-wf line, the version from `run.started.runner_version`). Ctrl-\ on an older runner kills it, as it does today |
| The new child opens new tabs in the wrong herdr workspace when the env comes from `wf detach`'s shell | 02 | the runner sends its own `Daemon::ENV_KEYS` env (Q2) |
| The daemon stops while a handover is under way | 02, 06 | `wf detach` refuses while stopping (01). The resume op refuses while stopping, and the runner keeps the run (06) |
| A signal that arrives during the last step is lost because the run ends | 02 | as with pause: `enter(DONE)` isn't a boundary. `wf detach` then reports `has ended` |
| Detaching mid-launch (between `turn.started` and `send_text`) would leave a prompt recorded but never typed | 03 | 03 checks only inside `watch_turn`'s loop, after the prompt is sent. `wait_ready` and `settle` don't check |
| Tests reaching the owner's real daemon or systemd | all | every test sets `XDG_STATE_HOME` to a temp dir and runs the daemon in a thread (the daemon cycle's rule). Nothing calls `systemctl` |

## Ship checkpoints (not slices)

Not reported at release (2026-12-11); the owner approved it on 2026-12-17, having used the feature successfully on real runs for days. No run ids are recorded.

- After 03: the owner detaches a real `wf run fix` mid agent turn from an SSH terminal and watches it deliver from the daemon (`wf show`, TUI).
- After 08 and 10: the owner tries the terminal key and the TUI key once each on a herdr-tab run the TUI started while the daemon was down. That's the pitch's last problem case.

## Slice audit

- **Minimal:** every slice traces to a pitch section (table above). Left out: `wf attach`, a Ctrl-C change, moving a running script, job control, starting the daemon (No Gos and Rabbit Holes). 05 (the `wf show` header) is separate from 02 because 02's event already shows in the event tail. The header line is presentation on its own.
- **Sufficient:** each slice names its files and the slice it builds on. Call sites touched: `Runner.new` gets a `detach_check:` (the flag the traps set, Q1) only from `CLI#run` and `CLI#resume` (02), and `Store#hold` an option to write the lock's `detach` field (02). The test constructors keep the nil default, as with `stop_check:`. `Runner#pause_if_stopping!`'s three callers get a sibling check (02: boundary and owner loop; 03: `watch_turn`). `Resume.prepare` and the `resume` op are unchanged (Q2).
- **No duplication:** one detach entry point (`Wf::Detach`, 01) is used by the CLI (01, 02), and the TUI (10) runs that command. The runner reuses its daemon checks when the terminal key (08) sets the flag in process.
- **Right-sized:** every slice is ≤ 200 by estimate. 02 sits at the breakpoint. If it runs over, the acknowledgement wait in `wf detach` moves to 04.
- **Floor:** 05 and 07 are small. Each is something the owner would miss (the history line, the discoverability the pitch's section 2 is about), each is in a different file from its neighbour, and each can be dropped or reordered on its own.

## Departures from the draft-slices procedure

- **Layout and format:** `cycles/detach/` (now `cycles/archive/detach/`), not `slices/detach/`. This repository's cycles live under `cycles/`, and `bin/cycle` reads that layout and the `Status:` lines (as in `cycles/archive/daemon/00-overview.md`). Slice files follow the repository's format with the skill's Job, size, axis and dependencies added. A slice whose Status mentions the owner makes `bin/cycle pick` ask the owner, so no ready slice's Status does.
- **Parallel waves:** the skill sequences slices strictly. The repository's cycles list waves of disjoint slices, so this one does too.
- **No product review:** there is no `pitches/.reviews/detach.md`, and `stress-test-pitch` has not been run. Planning was asked for by the developer. That's recorded here as an exception, not as a passing review or an approved bet.
- **Design decisions:** the developer asked that no product, UX or significant design decision be made while planning. The first draft left them as open questions Q1 to Q8; the owner decided them on 2026-12-10 (Decisions, above), and the slices now carry the decided behavior.
- **Calibration:** no PRs (above). Sizes are bottom-up × 1.5.
