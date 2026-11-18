# 02: questions in the inbox and the TUI

Status: done (2026-11-18).

## Goal

The owner finds a question where they already look, and answers it there: `wf inbox`, the TUI's inbox and answer form, and the run view. `wf reply` without `--run` works the way `wf answer` does since cycle 3.

## Behavior

- **`Views.asked_of_owner(store)`**, next to `Views.waiting_on_owner` in `views/support.rb`: every live run with an open, unanswered question, newest first, as `Asked(run, step, role, question, bound_key_id, asked_at, seq)`. The inbox and `wf reply` both use it.
- **The inbox** gains `asked` entries:

  ```
  asked    r-1a2b  build  dev (3m)  Use tabs or spaces?…
           reply: wf reply --run r-1a2b "<text>"
  ```

  The same read-only rules as `waiting`: bound to another key, or no key, shows `read-only: ...` instead of the reply line. A question that has an answer but is not yet delivered is not listed (nothing more is needed from the owner). `wf inbox` exits 1 when there is an `asked` entry. A run never has an `asked` and a `waiting` entry at once (an owner turn and an agent turn are never both open).
- **`wf reply` without `--run`** answers the one open question bound to this owner's key, and refuses with `BAD_STATE` when there is none (`wf: no run has a question for the owner in <state dir>.`) or several, listing one pasteable line per run, as `wf answer` does:

  ```
  wf: 2 runs have a question for the owner; name one:
    wf reply --run r-1a2b "<text>"   # build, dev: Use tabs or spaces?
    wf reply --run r-3c4d "<text>"   # build_2, dev: Should 03 keep the old flag?
  ```
- **The TUI:**
  - an `asked` entry renders like the inbox line, with `asked` as its kind;
  - Enter on an `asked` entry you own opens the form with the question in full and the text box, but no exit picker; Ctrl-S submits through `Actions::Reply`, and the bottom line says `replied <run>` after it;
  - Enter on a read-only `asked` entry only says why, as for `waiting`.
- **The run view** (`wf show` and the TUI's `v`) shows the open question under the step row it was asked in, `asked: <first line>`, then `answered` or `delivered`. Enter on that line opens the question and answer in the pager.
- **README**: the inbox kinds, `wf reply` without `--run`, and the TUI's reply form.

## Tests

- `Views.asked_of_owner`: one live run with an open question; a run whose question is answered but not delivered (not listed); a dead run (not listed); two runs, newest first.
- Inbox: an `asked` entry and its line, read-only with another key or no key, and `wf inbox` exiting 1.
- `wf reply` without `--run`: one question among two live runs goes to the right run; two questions are refused with both listed and nothing recorded; none is refused.
- TUI app and frames: Enter on an `asked` entry opens the reply form without exits; Ctrl-S calls `Actions::Reply` and shows `replied <run>`; a read-only entry says why; the run view row and its pager.
- AT-1 to AT-8 pass unchanged.

## Done when

A question shows in `wf inbox` and the TUI, the owner can answer it from either, and `rake test` passes.
