# 12: the TUI starts and resumes through the daemon

Status: not started.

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

## Deployment

Not applicable: behaviour without a daemon is unchanged.
