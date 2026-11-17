# 05: the TUI shell, with identity and the live inbox

Status: not started.

## Before starting

Read `04-gem-spike.md`. **If its `Owner:` line is empty, stop and run `wf blocked "the owner has not picked the TUI gem (04-gem-spike.md)"`.** Otherwise, add that gem to `wf.gemspec` and `Gemfile`, with a one-line justification in `DECISIONS.md`, and install it.

## Goal

`wf tui` starts, says who you are, shows the inbox (iteration 01) live, and quits cleanly.

## Behavior

- **Identity:** on start, load the owner key. With no key, print `wf: no owner key; run: wf owner init`, exit 64, and never enter the terminal UI. The header shows `owner <key_id>` and the state directory.
- **The inbox screen** renders `Views::Inbox` entries: `waiting`, `blocked`, `stale`, with read-only entries visibly marked. Up and down move the selection, the list re-polls the store every second, and the selection stays on the same run across redraws.
- **`q` or Ctrl-C** restores the terminal and exits 0.
- **Structure:**
  - `lib/wf/tui/` holds the gem-facing code.
  - A small `Wf::Tui::App` holds the state (entries, selection, screen) and an `update(event) -> state` that is testable without a terminal.
  - Rendering reads that state.
  - The poll interval and the clock are injected.

## Tests

- `App#update`: key events move the selection, a poll keeps the selection on the same run, and a vanished run moves the selection to the next entry.
- The no-key refusal, with exit 64 and no terminal setup.
- Rendering, through whatever screen-capture method the spike found for the chosen gem: the header and one row of each kind.

## Done when

`wf tui` in the main checkout shows the real inbox and updates when a run changes, and `rake test` passes.
