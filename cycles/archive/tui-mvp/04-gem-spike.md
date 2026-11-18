# 04: the TUI gem spike (owner checkpoint)

Status: done (r-fc44)

## Goal

Recommend the TUI gem. The owner chose a gem over stdlib-only, and the owner picks which one after reading this spike. No gem is added to the Gemfile, and no `wf tui` exists yet.

## What to do

1. List the candidates that are currently published *and* maintained. Check RubyGems and the source repositories for each: latest release, recent commits, Ruby 4.0 support, and whether it needs a native build. At least consider:
   - the pure-Ruby tty-\* family (`tty-reader`, `tty-cursor`, `tty-screen`, `tty-box`, `pastel`, `tty-prompt`);
   - `curses`;
   - any maintained Elm-style or immediate-mode Ruby TUI framework you find.

   Do not recommend anything from memory alone.
2. For the two strongest candidates, write a throwaway prototype under `tmp/spike-tui/`, which is git-ignored and never committed. Each prototype renders `Views::Inbox` (iteration 01) as a list you can move through with the arrow keys, re-polled every second, and opens a text box on Enter.
3. Score each against the cycle's needs:
   - lines of code for that prototype;
   - multi-line text input;
   - redrawing without flicker on a 1 s poll;
   - **testability**: can a test drive it with scripted keys and read the screen back without a real terminal? Iteration 08 depends on this;
   - dependency weight: transitive gems and native extensions;
   - how cleanly it stays inside `lib/wf/tui/`.

## Deliverable

A `## TUI gem spike` section in `SPIKES.md` with the candidates, the facts you checked (versions and dates), the scores, and one recommendation with a one-line reason. Fill in this file's `Recommendation:` line below. Leave `Owner:` empty.

## Done when

`SPIKES.md` has the spike, `Recommendation:` is filled in, and `rake test` passes (unchanged). The run's `wf done` summary names the recommendation, and says the owner must pick before iteration 05.

Recommendation: `ratatui_ruby` 1.5.2 — the only candidate with a headless test terminal (inject keys, read the rendered screen back) for iteration 08, plus built-in flicker-free diffing; runner-up is the pure-Ruby tty-reader/tty-cursor/tty-screen trio if dependency weight matters more (see SPIKES.md, "TUI gem spike").

Owner: tty-* trio for pure ruby. little more code, but at least we don't need a rust toolchain and lgpl nonsense
