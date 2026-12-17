# 03: clean and the TUI's g follow each run's mux

Status: done (2026-12-10). Choices made while building are in DECISIONS, "Cycle multiplexers 03": notably one resolver in the CLI for clean, `c` and `g`, and `App::Focus` gains `pane:` and `run:` beside `tab:`.

- **Depends on:** 02 (the record, both vocabularies, `Handle#run`).
  - **Parallel with:** 07 (wave 2).
- **Size:** S, est ~80 LOC (bottom-up ~55 × 1.5; analogue: none, team norm not established).
  - **Axis:** entry method (`wf clean`, the TUI's `c` and `g`).
- **Files:**
  - `lib/wf/cli.rb`: `clean_adapter` at `:600` and its uses at `:502` and `:608`; the TUI's focus wiring at `:656`;
  - `lib/wf/clean.rb` (an adapter per run);
  - `lib/wf/tui.rb` (`focus`, `:140`).

**Job:** When the owner cleans runs or presses `g`, wf talks to the multiplexer and server each run used, even when other runs used others. Observed via `wf clean` closing a herdr run's tabs and a tmux run's windows in one call (with fakes), and `g` asking the run's own adapter to focus.

## Goal

Overview D3, D18 for clean and focus. Notifications and `n`/`y` use the TUI's host multiplexer instead (08, 09).

## Behavior

### `wf clean`, and the TUI's `c`
- `Clean` takes a resolver, `->(mux) { adapter }`, cached per `{kind, socket}` for the call, from `Muxes.of_run`.
- An injected `@adapter` (tests) overrides it, as today.
- A kind that is not built gives that run `tabs left open (<error>)`, and the other runs are cleaned.

### `g`
- `Tui#focus` resolves the selected run's adapter and calls `focus(Handle(window_id, pane_id, run))`.
- Without a resolver, it shows `no multiplexer here` (D24).
- A window that `window_exists?` reports gone shows `<role>'s window is closed`.
- A tmux run's `focus` raises `NotImplementedError` until 08, which shows as `wf: mux :tmux can't focus yet`.

## Tests

- `test/clean_test.rb`: two runs, one recorded herdr and one recorded with a test kind and socket. Each adapter is asked only about its own run's windows, and both are closed.
- `test/tui_herdr_test.rb`:
  - `g` on a run recorded with a test kind calls that kind's adapter, with the run in the handle;
  - with no resolver, it shows the D24 notice.
- `rake test` passes; AT-1 to AT-11 unchanged.

## Done when

`wf clean` over runs that used different multiplexers asks each its own, `g` focuses through the run's own multiplexer, and `rake test` passes.

## Deployment

Not applicable: every existing run is herdr, so nothing changes until a tmux run exists. Rollback: revert.
