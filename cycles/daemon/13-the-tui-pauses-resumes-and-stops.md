# 13: the TUI pauses, resumes and stops

Status: not started.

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

## Deployment

Not applicable: TUI only.
