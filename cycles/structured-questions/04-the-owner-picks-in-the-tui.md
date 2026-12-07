# 04: the owner picks in the TUI

Status: not started.

- **Depends on:** 01 (the inbox entry's options). Built against the `pick:` keyword 02 adds to `Actions::Reply.call`; **merges after 02**. **Parallel with:** 02 (wave 1), 03.
- **Size:** S, est ~140 LOC (bottom-up ~90 × 1.5; analogue: the mobile TUI's tap-to-pick on the answer form, part 2, 48dad0e..7f06829). **Axis:** entry method (the TUI form).
- **Files:** `lib/wf/tui/app.rb` (`answer_form`, `form_key`, `App::Form`, `App::Submit`), `lib/wf/tui/frame.rb` (`form_layout`, `picker`), `lib/wf/tui.rb` (`submit`), README (the TUI paragraph).
- **Decided before this slice starts** (overview, "Decided" 3, 16, 17, 18): the first option preselected; inbox entries show a count ("(2 options)"); the picker labelled `pick:  `, moved with Tab and ←/→ only.

**Job:** When an agent's question has options, the owner opens its reply form in the TUI, picks one with a tap or Tab (the first is already picked) or picks **other** and types an answer, and submits, observed via the bottom line's `replied <run>` and `wf show <run>`'s `picked:`.

## Goal

The pitch's TUI reply form, on a phone over SSH as much as at a desk: one keypress (Ctrl-S on the preselected first option) answers the common case.

## Behavior

- **Opening the form** (`answer_form`, `app.rb:308`): an `asked` entry with options opens `App::Form` with `kind: :reply`, the question, and the options' labels plus **other** last as the picker's choices, `choice: 0` (owner decision 3). An entry without options opens today's form, with no picker.
- **The picker** (`Frame.picker`, `frame.rb:272`) draws for `:reply` with options as it does for exits: `[Spaces]  Tabs   other`, tappable through `App::Choose`, moved with Tab, ←, →. The options' descriptions are listed under the question, as the pitch shows (`  Spaces — matches the rest of the repo`), and cut with the question when the screen is short (`form_layout`, `frame.rb:239`).
- **The text field's label:** `note (optional)` while an option is picked, `your answer` while **other** is picked (the pitch's labels).
- **Submitting** (Ctrl-S): `App::Submit` gains `pick` (the picked label, or nil for **other**). With an option, an empty note is fine. With **other** and an empty field, the form shows a message and submits nothing (the pitch: refused in the form). `Tui.submit` (`tui.rb:208`) passes `pick:` to `Actions::Reply.call`; a rejection shows in the form as today, and Ok says `replied <run>`.
- Options never become exits: `App::Form#exit` and the start form's input fields are unaffected; the answer form for an owner step is unchanged.

## Tests

- `test/tui_reply_test.rb`: Enter on an `asked` entry with options opens the form with the options and **other**, the first picked; Tab and `App::Choose` move the pick; Ctrl-S with the first option and no note submits `pick: "Spaces"`, empty text; **other** with text submits `pick: nil`; **other** empty shows the form's message and no Submit; an entry without options opens today's form.
- `test/tui_form_frame_test.rb`: the picker row, the descriptions, and the field label for an option and for **other**, at 80 and 40 columns; a short screen cuts the question and options and keeps the picker and field.
- `test/tui_end_to_end_test.rb` or `test/tui_reply_test.rb`: `Tui.submit` passes `pick:` to an injected `reply:`; after 02 merges, through the real `Actions::Reply`, `wf show` says `picked:`.
- `rake test` passes; AT-1 to AT-12 unchanged.

## Done when

In the TUI, Enter on a question offering Spaces and Tabs opens a form with `[Spaces]  Tabs   other` and `note (optional)`; Ctrl-S records a signed answer picking Spaces and the bottom line says `replied <run>`; picking **other** with an empty field submits nothing; `rake test` passes on `structured-questions` after 02 and 04 are merged.

## Deployment

Not applicable: the TUI restarts onto a new wf with `R` (cycle tui-v2); an open form is lost on restart as today.
