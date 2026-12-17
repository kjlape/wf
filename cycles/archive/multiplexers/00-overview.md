# Cycle: multiplexers

Status: done (10 slices, all done 2026-12-10 on branch `multiplexers`; the live tmux agent check in 06 ran with the owner's approval, SPIKES.md; shipped in 0.6.0; Agent env 04a later superseded D21's first-window reuse; closed out and archived 2026-12-17). Written 2026-12-10, from `pitches/multiplexers.md` (M). Built with one worktree per slice, branched from `multiplexers` once the slice's dependencies had merged, each test-first with a commit per step and merged back when `rake test` passed. There was no `wf run` of this repository's workflow: the cycle changed the adapter seam that such a run depends on.

Baseline on `multiplexers` at 7885924: `rake test` 1157 runs, 6388 assertions, 0 failures, 0 errors, 0 skips (36.9 s).

## Goal

herdr becomes one backend behind `Wf::Adapter`, and tmux becomes the second. Each run uses the multiplexer its workflow declared, everywhere: the runner, `wf clean`, `wf resume`, the daemon and the TUI. That multiplexer, and for tmux its server, is recorded in the run's log. The log and the output use neutral words, and old logs still read. The design stays ready for a later "none" multiplexer.

What is already there:
- The seam itself, `Wf::Adapter` (`lib/wf/adapter.rb`). Its capabilities (`:status`, `:group`, `:notify`) are optional. Without `:status`, the runner ends a turn on the agent's result or at `turn_timeout` and warns once (`lib/wf/runner.rb:344`, `lib/wf/executors/agent.rb:119`, `:182`).
- The DSL accepts `mux :herdr` and `mux :tmux, session:` (`lib/wf/dsl.rb:67`, `:198`). The default is herdr (`:233`). `Definition::Mux` is at `lib/wf/definition.rb:72`.
- `Adapters::Herdr` (`lib/wf/adapters/herdr.rb`) is the only code that runs herdr. Its test drives a ScriptedShell (`test/herdr_adapter_test.rb:8`), which is the model for tmux's.
- `Bundle#calls?` reads the bound source with Prism, without evaluating it (`lib/wf/bundle.rb:39`). The daemon already uses it to ask whether a run needs a multiplexer (`lib/wf/daemon/recovery.rb:118`).

What leaks today:
- `CLI#adapter_for` raises for anything but herdr (`lib/wf/cli.rb:376`). `tui_adapter` and `clean_adapter` hard-code herdr (`:595`, `:600`).
- The daemon's probe calls `Adapters::Herdr#server_up?`, which the base interface lacks (`lib/wf/daemon.rb:53`). `Daemon#herdr` is at `:114`.
- `HerdrProbe` (`lib/wf/daemon/herdr_probe.rb`) is generic apart from its name.
- Recovery has `HERDR_WAIT`, `needs_herdr?` and `wait_for_herdr`, and it checks a `herdr:` message prefix (`lib/wf/daemon/recovery.rb`).
- `status` answers a single `herdr` value (`lib/wf/daemon/ops/status.rb`, `lib/wf/daemon/commands/status.rb:41`).
- Events: `session.opened{tab_id, pane_id}` (`lib/wf/runner.rb:513`, `:537`) and `group.opened{group_id}` (`:636`). They are read in:
  - `lib/wf/projection.rb:269`, `:274`, `:295`
  - `lib/wf/views/run.rb:76`
  - `lib/wf/clean.rb:225`
  - the runner's adopt path (`lib/wf/runner.rb:532`, `:587`)
  - `wf show` (`lib/wf/cli.rb:703`)
  - AT expectations in `acceptance/0*/expected_{events,projection}.yml`
- Environment variables: `Tui::StartRun::ENV_KEYS` (`lib/wf/tui/start_run.rb:22`); `Daemon::ENV_KEYS` and `STARTER_ONLY` (`lib/wf/daemon/spawner.rb:10`, `:15`); `Systemd::CARRIED` (`lib/wf/daemon/systemd.rb:21`).
- Strings:
  - `lib/wf/executors/agent.rb:113`
  - `lib/wf/runner.rb:347`
  - `lib/wf/tui/start_run.rb:55`, `:104`
  - `lib/wf/tui.rb:141`
- The test helper's `WfTestNoHerdr` (`test/test_helper.rb:25`).

## Decisions

There are three groups. D1 to D8 are the owner's decisions from before the pitch. D9 to D14 are the planner's build decisions, which nobody sees from outside. D15 to D27 are the owner's answers to the planning questions. A slice that finds a decision wrong stops and asks. Record each choice in DECISIONS under "Cycle multiplexers NN" as it lands.

### Owner, before the pitch

- **D1. tmux has no agent status.** The tmux adapter has no `:status` capability, so its `status` is `:unknown`. It tracks liveness only: whether the pane's foreground process is something other than its shell.
- **D2. One tmux session per run.** Each agent or session gets a window in the run's tmux session. The `:group` capability maps to that per-run session.
- **D3. The workflow selects and the run records.** `mux :herdr` (the default) or `mux :tmux` in the workflow. The run records its multiplexer, and clean, resume, the daemon and the TUI use each run's own. There is no machine default and no auto-detection.
- **D4. "No multiplexer" is out of scope.** It is a later pitch. Nothing added here may assume more than today's interface. The registry (D9) and health (D10) must be able to hold a "none" entry later without changing callers.
- **D5. Neutral vocabulary, both read.** New events write neutral fields. Every reader accepts both the old and the new fields (D15). `wf show` becomes neutral.
- **D6. Daemon status: one line per multiplexer.** The JSON keeps `"herdr"` and adds `"muxes"`. Recovery waits on the multiplexer each run uses (D19).
- **D7. The TUI on tmux.**
  - `g`: inside tmux, `switch-client`; otherwise, print the attach command.
  - Notifications: `display-message`.
  - `n` and `y`: inside tmux, a new window; otherwise, print the shell command.
- **D8. Process.** A pitch and a cycle. The owner reviews this plan before building starts.

### Planner (build decisions)

**D9. One registry builds every adapter.**
- A new `lib/wf/muxes.rb` (`Wf::Muxes`) maps a kind to its adapter class.
- It builds an adapter from a kind, env, invocation dir and options (`socket:`).
- It also answers "which multiplexer, and which tmux server, did this run use" (`Muxes.of_run(store, run)` → `{kind, socket}`). It checks, in order:
  1. `workflow.bound`'s recorded `mux` (from slice 02 on);
  2. the bound source's `mux` call, read with Prism without evaluating it, the way `Bundle#calls?` reads `agent`;
  3. otherwise `{kind: :herdr}`.
- Every caller goes through it: `CLI#adapter_for`, `clean_adapter`, the TUI's adapters and the daemon's probes.
- The DSL's `MUX_KINDS` stays in the DSL, and a test checks that it equals the registry's kinds.

**D10. Health is part of the interface.**
- `Adapters::Herdr#server_up?` becomes a base-interface method: `Adapter#health`, which answers the string the daemon's status line shows.
  - herdr keeps its values: `up`, `unreachable`, `not installed`. Recovery adds `waiting`.
  - tmux answers `installed (<version>)` or `not installed` (D19).
  - The base default is `"up"`.
- A new optional capability, `:restore`, means "after a reboot the multiplexer brings agents back by itself". herdr has it and tmux does not (SPIKES.md, tmux: "tmux restores nothing after a reboot").

**D11. Neutral internal names.**
- `Adapter::Handle` becomes `Struct(:window_id, :pane_id, :run)`. `run` is optional; an adapter that tags windows checks it (D25).
- `tab_exists?(id)` becomes `window_exists?(handle)`.
- `focus` takes a handle.
- Done once, in slice 01, before anything runs in parallel.

**D12. Env passed on.**
- The caller's pane and session variables are starter-only: `TMUX` and `TMUX_PANE`, like herdr's `HERDR_*`.
- What locates the default server is carried: `TMUX_TMPDIR`.
- A run never takes its tmux server from the caller's `$TMUX` (D18).

**D13. tmux facts come from the spike.**
- SPIKES.md, "tmux spike (tmux 3.7b, 2026-12-10)", is the reference for every command, flag and format in slices 06 to 09.
- Anything the spike did not check is named in the slice as "probe on an isolated server" (`tmux -L wf-probe-…`, never the owner's default server).

**D14. Tests never touch the owner's multiplexers.**
- Unit tests drive adapters through an injected shell.
- The real-tmux smoke test uses its own `-L` server, kills it in teardown, unsets `TMUX`, and skips when `tmux` is absent.
- It stays out of `rake test`, like `rake smoke` (`Rakefile:17`).
- `WfTestNoHerdr` becomes "no multiplexer answers" for every kind (slice 04).

### Owner answers to the planning questions

**D15. Event fields (was Q1).**
- `workflow.bound{mux: {"kind": "tmux", "socket": null}}`. `socket` is set only for tmux, and `null` means the default server. This is the one record of the run's multiplexer.
- `session.opened{mux, window_id, pane_id, ...}` and `group.opened{mux, group_id, ...}`.
- Readers accept the old `tab_id`/`pane_id`/`group_id`, and a log without `mux` is herdr.
- The projection's session rows are `{window_id, pane_id, status}`, and the projection gains `mux`.
- AT-1 to AT-12's expected files change accordingly, in slice 02 only. The owner agreed. (AT-12, `acceptance/012-dev-offers-options/`, came from master after planning and records `session.opened` too.)

**D16. Session naming (was Q2).**
- The name is `wf-<project>-<run>`, with every character outside `[A-Za-z0-9_-]` replaced by `_`. For example, `acme/storefront` gives `wf-acme_storefront-r-c41a`.
- The spike found that `.` and `:` make a session unaddressable by name, that `$1` reads as an id, and that names prefix-match.
- wf addresses sessions, windows and panes only by the ids tmux prints (`$n`, `@n`, `%n`). The name is for people.
- tmux refuses a duplicate name with `duplicate session: <name>`, and wf reports that as an error.

**D17. `mux :tmux, session:` is dropped (was Q3).** It is a load error that names the change, with a wf-migrate note (slice 10).

**D18. The tmux server.**
- By default, runs use the user's default tmux server.
- `mux :tmux, socket: "name"` chooses another, the one `tmux -L name` reaches.
- The socket is recorded in `workflow.bound` (D15). Every later use of the run uses the recorded socket and never the caller's `$TMUX`: the runner, resume, clean, `g`, the daemon and background runs.
- The adapter runs tmux with `TMUX` removed from its environment, so a plain `tmux` can't drift to `$TMUX`'s server (spike: "inside tmux a plain `tmux` reaches that socket"). It passes `-L <name>` when a socket is recorded.
- The TUI's own host adapter (D23) is the exception: it talks to the server the TUI runs in.
- This supersedes the planning question about background servers.

**D19. Daemon status (was Q4).**
- The tmux line is `tmux      installed (3.7b)` or `not installed`, from `tmux -V`.
- The herdr line is unchanged.
- Every registered multiplexer is always listed.
- The JSON has `"muxes": {...}` and keeps `"herdr"`.
- Recovery waits only on multiplexers with `:restore` (herdr). tmux runs recover at once, and their windows are reopened.

**D20. Every tmux run gets its own session, even without a worktree (was Q5).** The runner asks for a group for every run when the adapter wants one. herdr does not, so herdr is unchanged.

**D21. The first window.** The per-run session's initial window (which `new-session` always makes, with a shell) is used for the first agent. Later agents get new windows. No stray shell window is left behind. (Superseded by Agent env 04a in DECISIONS.md: the first agent gets a new window too, and the initial window is killed once it exists; still no stray shell window.)

**D22. Agent exit.** The agent command is typed into the window's shell, as herdr does, and never given as the window's command. So the shell stays when the agent exits, and wf never sets `remain-on-exit` (spike, ⚠ §10.3).

**D23. The TUI's host multiplexer (was Q7).**
- With `$TMUX` set, the host is tmux, on the server `$TMUX` names.
- Otherwise the host is herdr.
- Failing that, the TUI prints the shell command.
- `g` always follows the run's own multiplexer and server.

**D24. Wording (was Q6).** Name the multiplexer involved:
- `tmux is not installed; start it in a shell: …`
- `no multiplexer here`
- `tmux reports no agent status, so …`
- the `agent_unseen` hint only from multiplexers with status, so herdr's text is unchanged
- `wf show`: `session:  dev tmux window @3 pane %7 status -`

herdr runs read as today, apart from the neutral show line.

**D25. Id reuse.**
- tmux ids restart from `$0 @0 %0` when its server restarts (spike).
- At launch, each window is tagged with a window option, `@wf_run=<run id>` (`set-option -w -t <window_id> @wf_run <run>`).
- The tag is checked before adopting, closing or focusing a window. A missing window or a different tag counts as gone.

**D26. Notify.**
- `display-message -c <tty>` goes to every attached client, one call per line of `list-clients -F '#{client_tty}'`.
- With no client attached, nothing is shown and nothing is reported (spike: display-message with no client exits 0 and shows nothing).

**D27. The first prompt (was Q8).** tmux's `send_text` first waits, bounded by the start timeout, for a non-shell foreground process, then settles briefly. This is tmux only; the runner is unchanged.

**Pending (not a design question).** Nobody has checked whether live Claude Code and Pi accept a bracketed paste followed at once by Enter, or whether they want CR (tmux's default) or LF (`-r`). This is the "Live agent check" in slice 06's Done when, for the owner to run or approve.

## How the cycle runs

- One builder agent per slice, each in its own worktree branched from `multiplexers` after its dependencies have merged. Build test-first, with a commit per step. Merge back when `rake test` passes, then set the slice's `Status:` line.
- **The AT rule.** AT-1 to AT-12 pass unchanged through every slice except 02, which updates their expected files to D15's fields. No other slice edits `acceptance/`.
- **Old logs.** A log written before this cycle must project, show, clean, resume and recover as before. Slice 02 adds a fixture, `test/fixtures/old-herdr-log/`, which slices 03 and 04 reuse.
- The projection and the views stay pure. IO stays in the adapters, the CLI and `lib/wf/daemon/`.
- No test touches the owner's herdr or tmux (D14).
- Record small choices in DECISIONS under "Cycle multiplexers NN". Add your own heading at the end of the file: every slice appends there, so expect trivial merge conflicts.

## Slices

| # | Slice | Delivers | Depends on | Size | Lane | Files touched |
|---|---|---|---|---|---|---|
| 01 | [every mux comes from one registry](01-every-mux-comes-from-one-registry.md) | `Wf::Muxes` (`build`, `of_run`); `Adapter#health`, `:restore`; neutral internal names, `Handle#run`; DSL `mux :tmux, socket:` with `session:` dropped; `adapter_for` via the registry | none | M ~150 | head | new `lib/wf/muxes.rb`; `lib/wf/adapter.rb`, `lib/wf/adapters/{herdr,fake}.rb`, `lib/wf/bundle.rb` (`mux_call`), `lib/wf/dsl.rb` (`mux`), `lib/wf/cli.rb` (`adapter_for`), `lib/wf/daemon.rb` (default probe line), `lib/wf.rb`; renamed call sites in `lib/wf/{runner,clean,tui}.rb`, `lib/wf/tui/start_run.rb` |
| 02 | [a run records its mux in neutral words](02-a-run-records-its-mux-in-neutral-words.md) | D15's fields written; readers take both; `wf show` neutral; ATs updated | 01 | M ~120 | A | `lib/wf/runner.rb` (the appends, `adopt_session`, `rebuild_workspace`), `lib/wf/projection.rb`, `lib/wf/views/run.rb`, `lib/wf/clean.rb` (`open_tabs`), `lib/wf/cli.rb` (`show`), `lib/wf/muxes.rb` (`of_run` reads the record), `acceptance/0*/expected_*.yml`, new `test/fixtures/old-herdr-log/` |
| 03 | [clean and the TUI's g follow each run's mux](03-clean-and-the-tuis-g-follow-each-runs-mux.md) | `wf clean`, `c` and `g` build the run's own adapter (kind and socket) | 02 | S ~80 | A | `lib/wf/cli.rb` (`clean_adapter`, `tui_clean`, focus wiring), `lib/wf/clean.rb`, `lib/wf/tui.rb` (`focus`) |
| 04 | [the daemon reports and waits on each mux](04-the-daemon-reports-and-waits-on-each-mux.md) | one probe per kind; status lines; `muxes` + `herdr` JSON; recovery waits only on `:restore` | 01 | M ~150 | B | `lib/wf/daemon.rb`, `lib/wf/daemon/herdr_probe.rb` → `mux_probe.rb`, `lib/wf/daemon/recovery.rb`, `lib/wf/daemon/ops/status.rb`, `lib/wf/daemon/commands/status.rb`, `test/test_helper.rb` |
| 05 | [background runs carry their mux's environment](05-background-runs-carry-their-muxs-environment.md) | `TMUX_TMPDIR` carried, `TMUX*` starter-only; strings name the mux | 01 | S ~60 | C | `lib/wf/tui/start_run.rb` (`ENV_KEYS`, the two strings), `lib/wf/daemon/spawner.rb`, `lib/wf/daemon/systemd.rb`, `lib/wf/executors/agent.rb`, `lib/wf/adapter.rb` (`name`, `unseen_hint`), `lib/wf/adapters/herdr.rb` (its hint) |
| 06 | [an agent runs in its run's tmux session](06-an-agent-runs-in-its-runs-tmux-session.md) | `Adapters::Tmux`: bind!, group, launch (first window reused, `@wf_run` tag; reuse superseded by Agent env 04a), send_text, alive?, close, window_exists?, health; a group per run; real-tmux smoke test | 01 | M ~195 | D | new `lib/wf/adapters/tmux.rb`, `test/tmux_adapter_test.rb`, `test/tmux_smoke_test.rb`; `lib/wf/muxes.rb` (one line), `lib/wf/runner.rb` (`start`; the no-status warning), `Rakefile` (`smoke:tmux`) |
| 07 | [a resumed tmux run finds its agent](07-a-resumed-tmux-run-finds-its-agent.md) | tmux `adopt`/`await_agent` with the tag; reopen after tmux died | 06 | S ~80 | D | `lib/wf/adapters/tmux.rb`, `test/tmux_adapter_test.rb`, `test/tmux_smoke_test.rb` |
| 08 | [the TUI notifies and jumps inside tmux](08-the-tui-notifies-and-jumps-inside-tmux.md) | tmux `notify` (every client) and `focus` (switch-client or attach hint); `Muxes.host` | 03, 06 | S ~100 | A+D | `lib/wf/adapters/tmux.rb`, `lib/wf/muxes.rb` (`host`), `lib/wf/cli.rb` (`tui_adapter`), `lib/wf/tui.rb` |
| 09 | [the TUI starts runs in a tmux window](09-the-tui-starts-runs-in-a-tmux-window.md) | `n` and `y` in a window of the TUI's tmux session | 05, 08 | S ~60 | A | `lib/wf/tui/start_run.rb` (`call`, `resume`), `lib/wf/adapters/tmux.rb`, `lib/wf/tui.rb` (notice) |
| 10 | [the docs say how to run wf on tmux](10-the-docs-say-how-to-run-wf-on-tmux.md) | README, LEAKS, DECISIONS:25, wf-onboard, wf-migrate draft, `mise.toml` tmux pin if mise can supply one | 02–09 | docs | E | `README.md`, `LEAKS.md`, `DECISIONS.md`, `skill/wf-onboard/SKILL.md`, `skill/wf-migrate/<next>.md`, `mise.toml`/`mise.lock`, `wf-dev-brief.md` §10.3 |

Sizes are non-test LOC, estimated bottom-up and multiplied by 1.5. S means 100 or less, M means 200 or less.

**Changes since the first draft:**
- The DSL change (drop `session:`, add `socket:`) moved into 01, so 02 can record the socket and `lib/wf/dsl.rb` is no longer shared. 06 no longer touches it.
- 05 no longer carries `TMUX` (D18), so it shrank to env hygiene and strings.
- 06 grew with the first-window reuse (D21; superseded by Agent env 04a in DECISIONS.md) and the tag (D25). If it runs over 200, the split axis is the first-window reuse: ship windows-only first, then reuse the initial window in a follow-on.
- No slice is blocked any more.

### Waves (what can run at once)

| Wave | Slices, in parallel | Why they don't collide |
|---|---|---|
| 0 | 01 alone | It renames the handle and methods across the adapters, the runner, clean and the TUI, and it changes the DSL. Everything after builds on these names. |
| 1 | 02 (A), 04 (B), 05 (C), 06 (D) | 02: runner event appends, projection, views, clean, `cli.rb#show`, ATs. 04: daemon files and the test helper. 05: env lists and strings in `start_run.rb`, `spawner.rb`, `systemd.rb`, `agent.rb`, `adapter.rb`. 06: new tmux files, one `muxes.rb` line, `Rakefile`, and `runner.rb#start` plus the no-status warning. **Known touch points:** 02 and 06 both edit `runner.rb`, in different methods; merge 02 first and 06 rebases. 02 and 06 both touch `muxes.rb`, one method versus one registry line. |
| 2 | 03 (A, after 02), 07 (D, after 06) | 03: `cli.rb` clean and TUI wiring, `clean.rb`, `tui.rb`. 07: tmux files only. |
| 3 | 08 (after 03 and 06) | It joins lanes A and D: `tmux.rb`, `muxes.rb`, `cli.rb#tui_adapter`, `tui.rb`. |
| 4 | 09 (after 05 and 08) | `start_run.rb` (05 touched it earlier) and `tmux.rb`. |
| 5 | 10 | docs |

The critical path is 01 → 06 → 07/08 → 09 → 10, and lane A (02 → 03) joins at 08. Lanes B (04) and C (05) are independent after 01.

### Merge hotspots

| File | Slices | How to keep merges trivial |
|---|---|---|
| `lib/wf/cli.rb` | 01 (`adapter_for`), 02 (`show`), 03 (`clean_adapter`, `tui_clean`, focus wiring), 08 (`tui_adapter`) | different methods; 03 and 08 are sequential |
| `lib/wf/runner.rb` | 01 (renames), 02 (appends, adopt, `rebuild_workspace`), 06 (`start`, the warning at `:347`) | 02 merges before 06 |
| `lib/wf/muxes.rb` | 01 (creates), 02 (`of_run` reads the record), 06 (the tmux line), 08 (`host`) | one method or line each |
| `lib/wf/adapters/tmux.rb` | 06, 07, 08, 09 | lane D is sequential |
| `lib/wf/tui/start_run.rb` | 01 (renames), 05 (env and strings), 09 (host launch) | 09 depends on 05 |
| `lib/wf/tui.rb` | 01 (renames), 03 (`focus`), 08 (focus notice and host), 09 (notice) | sequential |
| `lib/wf/adapter.rb` | 01, 05 (`name`, `unseen_hint`) | 05 comes after 01 |
| `DECISIONS.md` | every slice | append your own heading at the end |
| `acceptance/**` | 02 only | |

## Done check (pitch) → slices

| # | Check | Delivered by | Proven where |
|---|---|---|---|
| 1 | a `mux :tmux` workflow runs end to end with a real agent in tmux, without herdr | 01, 06 | 06's smoke test (a stub agent on an isolated server); 06's live agent check (owner) |
| 2 | clean, resume and recovery use each run's own mux | 02, 03, 04, 07 | 03's clean test with a herdr and a tmux run side by side; 04's recovery test; 07's resume tests |
| 3 | old logs read as before | 02 | the fixture log in 02, reused in 03 and 04 |
| 4 | daemon status: one line per mux; JSON `muxes` + `herdr` | 04 | `test/daemon_cli_test.rb`, `test/daemon_test.rb` |
| 5 | the TUI inside tmux: notify, `g`, `n`, `y` | 08, 09 | scripted tmux with `TMUX` set; the owner's checkpoint after 09 |
| 6 | `rake test` green; the tmux smoke test passes on an isolated server and skips without tmux | all; 06, 07 | `rake test`, `rake smoke:tmux` |

## Prerequisites

| Prerequisite | Needed by | Delivered by | Status |
|---|---|---|---|
| tmux on the dev machine | 06 to 09 (smoke and manual) | none | tmux 3.7b is installed on the dev machine; CI runs only `rake test` (`.github/workflows/release.yml:33`), which needs no tmux |
| tmux CLI facts | 06 to 09 | the tmux spike | done: SPIKES.md, "tmux spike (tmux 3.7b, 2026-12-10)" |
| `ps -o tpgid=`, `ps -A -o pid=,pgid=,comm=` (procps) | 06, 07 | none | present on Linux (spike) |
| `Prism` | 01 | none | already used by `Bundle#calls?` |
| a mise tmux pin | 10 (optional) | 10 | **assumption**: whether mise can install tmux is unverified; 10 checks, and otherwise documents a system tmux |
| the live agent check (paste + Enter, CR or LF) | 06 Done when | the owner | pending |

There are no new gems.

## Calibration

Same departure as cycles daemon and resume: there are no PRs, and work lands by merging cycle branches. So `team norm: not established`, and sizes are bottom-up × 1.5. Recompute after 01, 02 and 06 land, and re-estimate 07 to 09 if they ran over.

## Risks

| Risk | Affects | Mitigation |
|---|---|---|
| The first prompt is pasted before the agent's TUI is up | 06 | D27: wait for a non-shell foreground (`ps -o tpgid=` differs from `#{pane_pid}`), then settle |
| Live agents treat the paste or the Enter differently from the spike's raw receiver (CR vs LF, Enter landing inside a paste) | 06 | the live agent check in 06's Done when, before the slice is called done |
| A window opens in `$HOME` when the cwd is missing (spike: exit 0, falls back) | 06 | compare `File.realpath(#{pane_current_path})` from the `-P -F` output with the asked cwd; on mismatch close and refuse, as herdr does. Never trust `#{pane_start_path}`. |
| `-e PATH` is ignored, and rc files rebuild PATH | 06 | `export PATH='<p>'; <command>` in the typed line, as herdr does |
| `display-message -p -t <missing>` exits 0 with empty output | 06, 07, 08 | existence only through `list-panes -t` or `has-session -t`, which exit 1 `can't find …` |
| Ids reused after a tmux server restart | 07, 03, 08 | D25: the `@wf_run` window tag is checked before adopt, close and focus |
| Server-global paste buffers leak on a failed paste | 06 | a unique `-b` name per send, and `delete-buffer` in an `ensure` |
| The first window's env and cwd: `new-session` ran before the agent's env was known | 06 | the first launch types `cd '<cwd>' && export K='v' …;` before the agent (D21; superseded by Agent env 04a: every launch opens its window with `-e`, and no value is typed). Whether `#{pane_current_path}` follows the typed `cd` in time for the check: probe on an isolated server. |
| A `-L` server still reads the user's `~/.tmux.conf` (`base-index`, plugins) | 06 | address only by ids, never by index; no global `set-option` |
| tmux sessions pile up | 03, 06 | clean kills each tagged window; killing a session's last window ends the session (spike) |
| A test reaches the owner's tmux server | 06 to 09 | D14 |
| An old client reads the daemon's single `herdr` field | 04 | kept, equal to `muxes.herdr` |
| A TUI on one tmux server can't `switch-client` to a run on another (spike: `no current client`) | 08 | compare socket paths and show the attach hint instead |

## Ship checkpoints

- During 06: the live agent check (owner).
- After 06: the owner runs a two-role `mux :tmux` workflow with a real agent, without herdr.
- After 09: the owner works one tmux run entirely from a TUI inside tmux (`n`, a notification, `g`).
- Before the release, the owner decides the version and whether the wf-migrate note ships (AGENTS.md).

## Slice audit

- **Minimal.** Every slice traces to a pitch section and a done check. Left out: a "none" multiplexer (D4), screen-scraped status, tmux-resurrect, machine defaults (D3).
- **Sufficient.** Every call site is owned by exactly one slice:

  | Call site | Slice |
  |---|---|
  | `cli.rb:376` | 01 |
  | `cli.rb:600`, `:608`, `:502` | 03 |
  | `cli.rb:595`, `:525`, `:588`, `:656` | 08 (`n` and `y` through it in 09) |
  | `daemon.rb:53` | 01, then 04 |
  | `recovery.rb`, `ops/status.rb`, `commands/status.rb` | 04 |
  | `spawner.rb:10`, `:15`; `systemd.rb:21` | 05 |
  | `start_run.rb:22`, `:55`, `:104` | 05 |
  | `agent.rb:113` | 05 |
  | `runner.rb:347` | 06 |
  | `tui.rb:141` | 03 |
  | `runner.rb:513`, `:537`, `:532`, `:587`, `:636`, `:144` | 02 |
  | `runner.rb:634` (a group for every run) | 06 |
  | `projection.rb:269`, `:274`, `:295` | 02 |
  | `views/run.rb:76` | 02 |
  | `clean.rb:225` | 02, then 03 |
  | `cli.rb:703` | 02 |
  | `dsl.rb:198` | 01 |
  | `test_helper.rb:25` | 04 |

- **No duplication.** One registry (01). The probe is generalized once (04). The host rule lives in one place (08), and 09 reuses it. Readers take both vocabularies in one place each (02).
- **Right-sized.** Every slice is estimated at 200 LOC or less; 06 is the closest, and its split axis is named above.
- **Floor.** 05 is small but droppable and file-disjoint. 03 is small, but it is the observable "clean uses the run's mux" step.

## Departures from the draft-slices procedure

- **Layout and format:** `cycles/multiplexers/`, not `slices/`, and the repository's slice format, as cycles daemon and resume recorded.
- **Parallel waves:** the skill sequences slices strictly, but the coordinator asked for parallel lanes. The waves and hotspots name the methods each slice touches.
- **No product review:** there is no `pitches/.reviews/multiplexers.md`. The owner shaped the decisions directly (D1 to D8 before the pitch, D15 to D27 in answer to the planning questions) and reviews this plan before building (D8). This is recorded as an exception, not as an approved bet. The pitch stays `status: pitched` until the owner starts the cycle.
