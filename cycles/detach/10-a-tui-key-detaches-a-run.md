# 10: a TUI key detaches a run

Status: not started; waits on the owner's Q5 (the key and whether it asks first), 00-overview.md.

- **Depends on:** 02, 09. **Parallel with:** 08 (wave 3).
- **Size:** M, est ~105 LOC (bottom-up ~70 × 1.5). **Axis:** entry method (the TUI).
- **Files:** `lib/wf/tui/app.rb` (the key on marked rows; a confirm and an `App::Detach` effect, as `ConfirmResume`/`App::Resume` are, `:207`, `:543`); `lib/wf/tui/buttons.rb` (a bar for marked rows and the confirm bar); `lib/wf/tui/frame.rb` (the bar choice and confirm line); `lib/wf/tui.rb` (run the effect, the notice); `lib/wf/cli.rb` (`tui`: a `detach:` lambda calling `Wf::Detach` with `via: "tui"`).

**Job:** When the owner sees a run held by a terminal in the TUI, one key (after a confirm, if the owner wants one) moves it to the daemon, observed via `[[OWNER Q5]]` on a marked row, then the notice `r-c41a is now in the daemon` (or 04's waiting line, or a refusal), and the marker gone on the next poll.

## Goal

Pitch section 3's key, "the same way Enter-then-`y` resumes a stale run". Rows without the marker (09) don't offer it.

## Behavior

- `[[OWNER Q5]]` key, recommended among the keys free on all three screens (`D`, `b`, `h`, `m`, `x`). Recommended with a confirm: `detach r-c41a to the daemon? (y/n)`, then `y`.
- On `y`: the loop runs the `detach:` lambda off the key path, as `resume:` is run (`lib/wf/tui.rb:116`). `Wf::Detach` (01) with `via: "tui"` gives the notice text: 02's success line, 04's waiting line, or a refusal.
- The footer bar for a marked row names the key. The confirm bar is `y detach`, `n cancel`.

## Tests

- `test/tui_detach_test.rb` (`App` is pure): the key on a marked row sets the confirm, `y` sets the effect, `n` and Esc clear it. On an unmarked row the key does nothing.
- `test/tui_buttons_test.rb`: the new bars.
- The CLI lambda against 02's harness: a terminal run moves, and the notice is the success line.

## Done when

The key on a terminal-held run, with its confirm, moves the run to the daemon and shows the notice, rows not held by a terminal don't offer it, and `rake test` passes.

## Deployment

Not applicable. Rollback: revert.
