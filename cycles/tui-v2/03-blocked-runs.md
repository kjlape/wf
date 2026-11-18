# 03: blocked runs

Status: not started.

## Goal

The owner finishes with a run in the TUI: dismisses a blocked run with a note, and cleans an ended run's worktree, branch and tabs. Today both are shell commands, and every blocked run in the 2026-11-18 session ended with both.

## Behavior

- **`d` on a blocked inbox entry**, or on the run view of a blocked run, opens a form like the reply form, titled `dismiss <run>  <step>  <reason>`, with no exits and the blocked text as its question. ctrl-s submits through `Actions::Dismiss` (the same checks and signed `run.dismissed` as `wf dismiss`), and the note may be empty. On Ok, the bottom line says `dismissed <run>`. The entry leaves the inbox on the next poll. A rejection stays on the form, verbatim. `d` on any other entry says `only a blocked run can be dismissed`.
- **`c` on the runs list or the run view** cleans that run as `wf clean` cleans one run without `--force` (decision D): `Wf::Clean` for the one run, through the herdr adapter for its tabs. Its one-line result (`cleaned: ...` or `left alone: ...`) is the bottom line. A run that is still running is left alone, as `wf clean` leaves it. `--force` is never available from the TUI.
  - `Wf::Clean` grows a way to clean one named run without `--force`, if it does not have one, so the TUI and `wf clean` share it. `wf clean`'s behavior and output do not change.
- **A dismissed run** shows `dismissed` in the runs list's state column, so the owner can tell which ended runs still wait on them.
- **Help lines** include `d dismiss` on the inbox when a blocked entry is selected, and `c clean` on the runs list and the run view.
- **README**: `d` and `c`.

## Tests

- App: `d` on a blocked entry opens the dismiss form, and on a waiting entry gives the notice. ctrl-s asks for a submit of kind `:dismiss`. Ok shows `dismissed <run>`, and a rejection stays on the form. `c` on the runs list asks for a clean of the selected run.
- The loop: a `:dismiss` submit calls `Actions::Dismiss` with the run, the note and the key. A clean calls the one-run clean and shows its line.
- `Wf::Clean` for one run without force: cleans an ended, merged run; leaves alone a running one and one with uncommitted changes, with the same lines `wf clean` prints.
- Views: the runs list shows `dismissed`.
- AT-1 to AT-8 pass unchanged.

## Done when

A blocked run can be dismissed, and an ended run cleaned, from the TUI, with the same results as `wf dismiss` and `wf clean`, and `rake test` passes.
