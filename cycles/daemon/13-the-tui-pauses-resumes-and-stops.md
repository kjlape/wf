# 13: the TUI pauses, resumes and stops

Status: done.

- **Depends on:** 09 (a stop that can start without waiting), 10 (resume a paused run), 12 (the TUI's daemon paths; same files). **Parallel with:** 11 (wave 3).
- **Size:** M, est ~150 LOC (bottom-up ~100 × 1.5). **Axis:** entry method (the TUI) for stop and paused runs.
- **Files:** `lib/wf/tui/app.rb` (Enter on paused, `S`, confirm forms), `lib/wf/tui/frame.rb` (top line notes, confirm lines), `lib/wf/tui/buttons.rb` (`PAUSED` bar, `S` on the inbox bar), `lib/wf/tui.rb` (the loop calls stop and daemon status), `lib/wf/cli.rb` (`tui`: `stop:`, `daemon:` lambdas).

**Job:** When the owner is in the TUI (on the phone, say), they can stop everything for maintenance, see each paused run with when and why, and resume one, and they see when the daemon runs an older wf, observed via the `S` confirm, the top line `stopping (kernel update): 2 to pause`, a paused entry's Enter-`y` notice `resuming r-x in the daemon`, and `daemon wf 0.3.0: wf daemon restart` on the top line.

## Goal

Pitch sections 4 to 6 in the TUI (overview D11). The pitch's stop "the TUI has the same action".

## Behavior

- **Paused entries** (02 renders them): Enter asks `resume r-x? (paused <when> by the owner, <why>)` y/n; `y` resumes through `wf daemon resume`'s path (10), notice as 12's. Without a daemon: `the daemon is not running; wf daemon start`. The bar for a selected paused entry is `PAUSED` (`enter resume`, `v run`, ...).
- **`S`** in the inbox: a one-line form `stop: pause every run; why?` (Enter submits, Esc cancels). Submitting calls `Daemon::Stopping.begin(env, why:)` (09: writes the request, sends `stop` when the daemon runs) and returns at once.
- **Top line:** while a stop request is set: `stopping (<why>): <n> to pause` (n = live runs on the machine), replacing `live <n>`; when the daemon's `version` (from `daemon.json`, read each poll) differs from `VERSION`: `daemon wf <v>: wf daemon restart`, among the existing notes (`OUTDATED`, `UNTRUSTED`, the pin note) and cut the same way.
- Kills (`--timeout`, `--now`) stay in the shell: the TUI's stop never kills.
- View logic stays pure (`app.rb`, `frame.rb`); the IO is in `Tui.run`'s loop and `CLI#tui`'s lambdas, as `clean:` and `resume:` are.

## Tests

- `test/tui_app_test.rb`: Enter on a paused entry asks, `y` sets the resume request, `n` cancels; `S` opens the form, Esc cancels, Enter with `kernel update` asks the loop to stop with that why; the top line with a stop request and with a version mismatch, at 80 and 40 columns.
- `test/tui_loop_test.rb` (or the existing loop test): the stop lambda is called once with the why; the paused resume goes to the daemon (a daemon in a thread, fixture child).
- `rake test` passes.

## Done when

In the TUI, `S` with a why starts a stop and the top line counts the runs still to pause; a paused run shows when and why and resumes in the daemon on Enter-`y`; an older daemon shows `daemon wf <v>: wf daemon restart`; and `rake test` passes.

## Decisions (made while building)

- **Paused y has its own lambda.** `Tui.run(paused:)` (run -> `StartRun::ResumeOk` or `Rejected`) beside `resume:`; `App::Resume` gained `paused` (default false) and `App::ConfirmResume` gained `paused_at` and `why` (`paused?`). `CLI#tui_resume_paused` calls 10's `Resume.ready!`, then `Resume.resume` on a `Stores` of the run's own root alone (not the home one, so the id is `<run>@<project>` and a plain id of this project's is never ambiguous with another's); a refusal is the notice verbatim (`wf: the daemon is not running; wf daemon start`, `wf: wf is stopping; wf daemon start first`). No tab is ever opened for a paused run.
- **The confirm line** is `resume <run>? (paused <local %Y-%m-%d %H:%M> by the owner, <why>)`, the `, <why>` left out without one. The bar for a selected paused entry is `Buttons::PAUSED` (as `STALE`).
- **`S` is on every inbox bar** (`INBOX`, `STALE`, `PAUSED`; not `BLOCKED`, which would then wrap at 80 columns; the key works there too). It is the form kind `:stop` (title `stop: pause every run; why?`, bar `[enter stop] [esc cancel]`): enter (or ctrl-s) submits, an empty why is a stop without one (D4's `why: null`). While a stop is under way `S` says `already stopping (<why>)` and opens nothing. The form is the confirmation.
- **`Tui.run(stop:)`** (why -> the notice) is `CLI#tui_stop`: `Daemon::Stopping.begin` only, never `wait`, so nothing is killed. Notice: `stopping (<why>): every run pauses at its next step`, or `the daemon did not stop (<error>)` when the daemon refused the op.
- **`Tui.run(daemon:)`** (-> `App::Machine{stopping, why, to_pause, version}`, carried by `App::Poll#machine`) is `CLI#tui_machine`, asked on every poll: the status op's `stopping` when the daemon answers, else (or when it says none) `StopFlag#request`; `to_pause` is `Stores.machine(...).live_runs.size`, counted only while stopping; `version` is `CLI#tui_daemon_version(status)`, the one seam for the mismatch rule: slice 11's `Daemon::Version.other(env)` when it is loaded (guarded with `defined?`), else the status op's `version` when it differs from `VERSION`.
- **The top line:** the stop note is the first of the notes (`stopping (<why>): <n> to pause`, `stopping: <n> to pause` without a why) and `live <n>` is left out while it shows, so the count survives at 40 columns, where the start is cut as for the other notes. The daemon note `daemon wf <v>: wf daemon restart` sits after `OUTDATED` and before `UNTRUSTED` and the pin note.
- **Tests:** the App, frame and loop tests are in `test/tui_pause_test.rb` (new) rather than `tui_app_test.rb`; the daemon ones (paused resume, refusals, `S` with a daemon and without, the version) in `test/tui_daemon_test.rb`, with 12's daemon in a thread. `test/tui_buttons_test.rb`'s inbox bar expectations now include `[S stop]`.

## Deployment

Not applicable: TUI only.
