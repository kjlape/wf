# 09: the TUI marks runs held by a terminal

Status: done. `[in a terminal]` on the runs list, the run screen's header and the inbox's waiting and asked rows (and in `wf inbox`), from `Views.in_terminal?` and the daemon's held runs (`App::Machine#held`, from `tui_machine`'s status poll; none when the daemon is not running).

- **Depends on:** none. **Parallel with:** 01 (wave 0), and with everything up to 10.
- **Size:** S, est ~90 LOC (bottom-up ~60 × 1.5). **Axis:** entry method (the TUI).
- **Files:** `lib/wf/views/runs.rb` (`Row` gets `terminal`), `lib/wf/views/inbox.rb` (`Entry` gets `terminal` for waiting and asked rows), `lib/wf/views/run.rb` (`Header` gets `terminal`); `lib/wf/tui/frame.rb` (the tag on rows and header); `lib/wf/tui.rb` and `lib/wf/cli.rb` (`tui`: the set of daemon-held runs, from the poll that already reads the daemon's status, `tui_machine`, `lib/wf/cli.rb:560`).

**Job:** When the owner looks at the TUI, a live run held by a terminal is marked as such and one held by the daemon isn't, observed via `[in a terminal]` on those rows.

## Goal

Pitch section 3's marker. It's useful before detach exists, since it tells the owner which runs die with a terminal, so it's off the critical path. The inbox has no row for a live run unless it waits on the owner or was asked something (`lib/wf/views/inbox.rb:43`), so the marker goes where Q5 decided: the runs list, the run screen and the inbox's waiting and asked rows, with no new inbox kind. `wf daemon status` already makes the same split (`lib/wf/views/daemon.rb:21`, `in a terminal`).

## Behavior

- **Which runs:** live (lock held) and not in the daemon's registry. With the daemon not running, every live run. The views stay pure: the caller passes the set of daemon-held runs (`[root, run]` pairs, as `Daemon::Commands::Status#runs` builds, `lib/wf/daemon/commands/status.rb:59`).
- **Where:** the runs list (`r`), the run screen's header (`v`), and the inbox's waiting and asked rows. No new inbox kind: a terminal-held run that waits on nobody stays off the inbox.
- **Look:** `[in a terminal]` in the detail column, as `[read-only]` sits (`lib/wf/tui/frame.rb:308`), and on narrow screens on the detail line.
- `wf inbox` (plain text) prints the same tag where the TUI does, since they share `Views::Inbox`.

## Tests

- `test/runs_view_test.rb`, `test/inbox_test.rb`, `test/run_view_test.rb`: a held lock not in the given daemon set is marked, and one in it isn't. A stale run is never marked.
- `test/tui_frame_test.rb`: the tag on a wide and a narrow row.

## Done when

The runs list, the run screen's header and the inbox's waiting and asked rows show `[in a terminal]` for terminal-held live runs only, and `rake test` passes.

## Deployment

Not applicable: views. Rollback: revert.
