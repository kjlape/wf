# 12: the TUI starts and resumes through the daemon

Status: done.

- **Depends on:** 05 (`start` and `resume` ops, `Daemon::Client`). **Parallel with:** 08, 09, 10 (wave 2).
- **Size:** S, est ~60 LOC (bottom-up ~40 × 1.5). **Axis:** entry method (the TUI).
- **Files:** `lib/wf/cli.rb` (`tui`'s `start:` lambda, `tui_resume`), `lib/wf/tui/start_run.rb` (`StartRun.via_daemon`, `resume_via_daemon`, and their results), `lib/wf/tui.rb` (`resume_notice` and the start notice text).

**Job:** When the owner presses `n` (or Enter then `y` on a stale run) in the TUI, from a phone over SSH or anywhere, with the daemon running, the run goes to the daemon instead of a herdr tab, so it doesn't depend on that session, observed via the notice `r-c41a started in the daemon` (or `resuming r-20d4 in the daemon`).

## Goal

Pitch section 2: the TUI uses the daemon when it's running, and a tab as today when it isn't.

## Behavior

- `CLI#tui`'s `start:` lambda: when `Daemon::Client.running?(@env)`, `StartRun.via_daemon(workflow:, request:, cwd: @cwd, env: @env, root: project.state_root)` sends `start` (inputs parsed from the request text as `StartRun.command` does) and returns `StartRun::Ok.new(workflow:, tab: nil)` with the run id, or `Rejected` with the daemon's error; otherwise `StartRun.call` as today. The answer form's notice: `<run> started in the daemon` (daemon), unchanged for a tab.
- `CLI#tui_resume`: after its `Resume.prepare` checks, `resume` through the daemon when it's running (`ResumeOk.new(run:, tab: nil)`), else the tab as today. Notice: `resuming <run> in the daemon`.
- A daemon that is stopping refuses; the notice is its error (`the daemon is stopping (...)`), and nothing falls back to a tab (a stop means nothing new starts).

## Tests

- `test/tui_app_test.rb` / `test/start_run_test.rb` (whichever holds `StartRun` today): with a daemon in a thread and the fixture child, `start:` returns the daemon's run id and the run is held by the daemon; with no daemon, the recording fake adapter gets the `wf run` tab as before; with a stopping daemon, `Rejected` with its error and no tab.
- The same three for resume.
- `rake test` passes.

## Done when

With the daemon running, the TUI's `n` and stale `y` start and resume runs in the daemon and say so; without it, they open herdr tabs as before; and `rake test` passes.

## Decisions (made while building)

- **`StartRun::Ok` gained `run`** (default nil, so `Ok.new(workflow:, tab:)` still works): set with `tab: nil` when the daemon started the run. The start notice lives in `App#answered` (`lib/wf/tui/app.rb`, one line outside the slice's file list): `<run> started in the daemon` when `run` is set, else `started wf run <workflow> in tab <tab>` as before. `resume_notice` (`tui.rb`) says `resuming <run> in the daemon` for a `ResumeOk` with no tab; `<run>` is the id as the TUI shows it (`r-20d4@beta` for another project's).
- **`CLI#tui_start(workflow, request)`** replaces the inline `start:` lambda, so it can be tested; it and `tui_resume` ask `Daemon::Client.running?(@env)` (lock held and `status` answered within 2 s) on each press, and use the tab only when that says no.
- **No fallback once the daemon was chosen.** Any `ok: false` answer is `Rejected` with the daemon's error, verbatim; a `Client::Down` during the request (it stopped answering after `running?` said yes) is `Rejected` with its message too, because the daemon may have started the run and a tab would start it twice. A stopping daemon's refusal is today the child's own line, `wf: wf is stopping (<why>); nothing new starts until wf daemon start` (the runner reads the stop flag); if 09 makes the daemon refuse `start`/`resume` itself while stopping, its error reaches the notice the same way.
- **`StartRun.daemon(env, request)`** is the one place both ops go through: it adds `env.slice(*Daemon::ENV_KEYS)`. `start_run.rb` refers to `Daemon::Client` and `Daemon::ENV_KEYS` at call time and requires nothing new, since `daemon/spawner.rb` requires `tui/start_run` (the CLI loads both). Malformed `--input` lines are refused before any request, as `StartRun.call` refuses them.
- **The resume goes to the daemon after `tui_resume`'s `Resume.prepare` checks,** with `root` the run's root and `dir` its recorded directory (`Resume.target`), `recover` left out (the op's default), as `wf resume --background` does.
- **Tests:** `test/tui_daemon_test.rb` (new) runs a `Wf::Daemon` in a thread on a temp state dir with the fixture child, as `daemon_background_test.rb` does (its setup is copied rather than shared, to stay out of that file while 08–10 edit it). A refusal test uses an untrusted workflow: the TUI's form asks for declared inputs, but `StartRun.via_daemon` sends what it is given, so a form loaded before workflow.rb gained an input (or any other client of `start`) still reaches the daemon without it; the follow-up makes the rejection the child's `wf: workflow :<wf> needs --input ...` line rather than its usage line (tested here).

## Deployment

Not applicable: behaviour without a daemon is unchanged.
