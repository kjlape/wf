# 10: a TUI key detaches a run

Status: not started; ready to build after 02 and 09 (Q1, Q5 and Q8 decided: `D` with a confirm runs `wf detach`; the README lands here).

- **Depends on:** 02, 09. **Parallel with:** 08 (wave 3).
- **Size:** S, est ~90 LOC (bottom-up ~60 × 1.5). **Axis:** entry method (the TUI).
- **Files:** `lib/wf/tui/app.rb` (the key on marked rows; a confirm and an `App::Detach` effect, as `ConfirmResume`/`App::Resume` are, `:207`, `:543`); `lib/wf/tui/buttons.rb` (a bar for marked rows and the confirm bar); `lib/wf/tui/frame.rb` (the bar choice and confirm line); `lib/wf/tui.rb` (run the effect, the notice); `lib/wf/cli.rb` (`tui`: a `detach:` lambda that runs `wf detach <run>` from `bin_dir`, as `tui_start` finds wf); `README.md` (the cycle's docs, Q8).

**Job:** When the owner sees a run held by a terminal in the TUI, `D` and then `y` at `detach r-c41a to the daemon? (y/n)` moves it to the daemon, observed via the confirm on a marked row, then the notice `r-c41a is now in the daemon` (or 04's waiting line, or a refusal), and the marker gone on the next poll.

## Goal

Pitch section 3's key, "the same way Enter-then-`y` resumes a stale run". Rows without the marker (09) don't offer it.

## Behavior

- `D` on a marked row, in the inbox, the runs list and the run screen (free on all three). It asks `detach r-c41a to the daemon? (y/n)` first, through a `ConfirmResume`-like confirm; `y` detaches, `n` and Esc cancel.
- On `y`: the loop runs the `detach:` lambda off the key path, as `resume:` is run (`lib/wf/tui.rb:116`), since `wf detach` may wait up to about 30 s (02). The lambda shells out to `wf detach <run>` (qualified `<run>@<project>` for another project's run) and turns its output into the notice: 02's success line, 04's waiting line, or a refusal. There is no TUI-specific signal or `via`: the run records `via: "command"`, and nothing in the runner changes for this slice.
- The footer bar for a marked row names `D detach`. The confirm bar is `y detach`, `n cancel`.
- **Docs (Q8), the cycle's README work:** `wf detach <run>` among the commands (the refusals in brief, and that it waits for a script); the start-up hint and Ctrl-\ in the run's terminal; `D` and `[in a terminal]` in the TUI keys table; and the cleanup paragraph (README.md:161) adds a detach to what has not ended a run (its cleanup runs when the run ends in the daemon). No `skill/wf-migrate` note, and `wf-onboard` is unchanged.

## Tests

- `test/tui_detach_test.rb` (`App` is pure): `D` on a marked row sets the confirm, `y` sets the effect, `n` and Esc clear it. On an unmarked row `D` does nothing.
- `test/tui_buttons_test.rb`: the new bars.
- The CLI lambda against 02's harness: a terminal run moves, `run.detached` has `via: "command"`, and the notice is `wf detach`'s success line. A refusal (daemon not running) becomes the notice and the run stays.

## Done when

`D` on a terminal-held run, with its confirm, moves the run to the daemon and shows the notice, rows not held by a terminal don't offer it, the README documents detach, and `rake test` passes.

## Deployment

Not applicable. Rollback: revert.
