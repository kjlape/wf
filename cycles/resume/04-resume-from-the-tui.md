# 04: resume from the TUI

Status: done. Enter and `y` on a stale entry (and Enter on a stale runs row, `r` in a stale run's view) resumes it in its own herdr tab; the stale line names `wf resume <run>`. Choices as built are in DECISIONS (cycle resume 04).

## Goal

When the owner sees a stale run in the TUI, they can resume it without a shell, as tui-v2 made every other step of their loop. Today Enter on a stale entry says only `see wf show <run>` (`lib/wf/tui/app.rb:167`).

## Behavior

- **Enter on a stale entry** asks on the bottom line: `resume <run>? y/n (<step>, last event <age> ago)`. `y` starts `wf resume <run>` in its own herdr tab, through the same code as `n` (`lib/wf/tui/start_run.rb`): `adapter.bind!`, then a tab labelled `wf resume <run>` in the TUI's cwd. Without herdr it gives the shell command, as `n` does. The run keeps running after the TUI quits.
- The same key works on a stale run in the runs list and the run view, where the header already says `stale`.
- `App` stays pure. `y` sets a request the loop carries out (like `App::Submit`). The result comes back as a notice: `resuming <run> in tab <id>`, or the refusal text.
- **The stale line names the command** in `wf inbox` (`lib/wf/views/inbox.rb:81`) and the TUI frame (`lib/wf/tui/frame.rb:172`): `... (no runner holds this run; wf resume <run>)`. The key help on a stale entry says `Enter resume`.
- README's TUI keys and `wf inbox` sections say so. DECISIONS records the confirm step.

## Tests

- `test/tui_app_test.rb`: Enter on stale asks, `n` cancels, and `y` makes the resume request; refusal and success notices.
- A test beside `test/tui_start_run_test.rb` for the resume launch: the command line, the label, and the no-herdr fallback.
- `test/inbox_test.rb` and `test/tui_frame_test.rb`: the stale line's new wording.
- AT-1 to AT-11 pass unchanged.

## Done when

A stale run is resumed from the TUI with Enter and `y`, it runs in its own tab, the stale line names `wf resume`, and `rake test` passes.
