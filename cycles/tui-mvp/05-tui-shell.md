# 05: the TUI shell, with identity and the live inbox

Status: done (r-e787).

## Before starting

Read `04-gem-spike.md`. **If its `Owner:` line is empty, stop and run `wf blocked "the owner has not picked the TUI gem (04-gem-spike.md)"`.** The owner picked the **tty-\* trio** (`tty-reader`, `tty-cursor`, `tty-screen`): pure Ruby and MIT, with no native code. Add those three to `wf.gemspec` as runtime dependencies, add a one-line justification to `DECISIONS.md` (the owner's pick: no Rust toolchain, no LGPL; see SPIKES "TUI gem spike"), and `bundle install`.

The spike's tty prototype may still be on disk at `.wf/worktrees/r-fc44/tmp/spike-tui/` (`app.rb`, `tty.rb`, `test_spike.rb`). Read it if it is there, but do not copy it in wholesale: it was throwaway code.

## Goal

`wf tui` starts, says who you are, shows the inbox (iteration 01) live, and quits cleanly.

## Behavior

- **Identity:** on start, load the owner key. With no key, print `wf: no owner key; run: wf owner init`, exit 64, and never enter the terminal UI. The header shows `owner <key_id>` and the state directory.
- **The inbox screen** renders `Views::Inbox` entries: `waiting`, `blocked`, `stale`, with read-only entries visibly marked. Up and down move the selection, the list re-polls the store every second, and the selection stays on the same run across redraws.
- **`q` or Ctrl-C** restores the terminal and exits 0.
- **Structure.** With tty-\*, there is no framework and no headless terminal, so wf owns these layers. Each one is testable on its own:
  - `Wf::Tui::App`: the state (entries, selection, mode, text buffer) and `update(event) -> state`. It is gem-free.
  - `Wf::Tui::Frame.build(app, width:, height:) -> [String]`: the screen as exactly `height` lines, each padded or cut to `width`. It is pure and gem-free. **This is what tests read instead of a terminal.**
  - `Wf::Tui::Painter`: the only code that writes escape codes (`tty-cursor`, `tty-screen` for the size). It homes the cursor and overwrites every line, never clears the screen, and skips a frame identical to the last one. Keep it as small as possible, because it is the one layer the tests trust rather than read.
  - `Wf::Tui::Input`: `TTY::Reader` over an injectable input IO. Wait for input with a timeout (`IO#wait_readable`), then `read_keypress(nonblock: true)`, so the loop polls the store about once a second without blocking on keys. Map keypresses to `App` events.
  - The loop: input or tick → `App#update` → `Frame.build` → `Painter`. The poll interval and the clock are injected.
- **The empty inbox** renders `nothing needs you`. The spike's ratatui prototype crashed on an empty list, so test it here too.

## Tests

- `App#update`: key events move the selection, a poll keeps the selection on the same run, and a vanished run moves the selection to the next entry.
- The no-key refusal, with exit 64 and no terminal setup.
- `Frame.build`: the header, one row of each kind, read-only marking, the empty inbox, and lines exactly `width` wide and `height` tall (including a cut long question).
- `Input`: escape bytes written to a pipe (up, down, Enter, `q`, Ctrl-C) come out as the right `App` events.
- `Painter`: an identical frame writes nothing, and a changed frame writes no clear-screen code.

## Done when

`wf tui` in the main checkout shows the real inbox and updates when a run changes, and `rake test` passes.
