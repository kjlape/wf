# 06: answering from the TUI

Status: done (r-a354).

## Before starting

The owner has added `workflow :gated` to `workflow.rb` (see the overview's checkpoints). This iteration does not depend on that, but its done criterion does.

## Goal

Answer a waiting human step without leaving the TUI. This is the first time a TUI action becomes an owner-authored event in the log.

## Behavior

- **Enter on a `waiting` entry you own** opens the answer form. Enter on a read-only, `blocked` or `stale` entry shows why it cannot be answered here (for `blocked` and `stale`, a one-line hint such as "see `wf show <run>`").
- **The form** shows the question in full, lets you pick one of the offered exits, and has a multi-line text box. Submit calls `Actions::Answer` (iteration 03). Esc cancels, and nothing is written.
- **On `Ok`,** the form closes and the inbox shows the entry gone on the next poll. **On `Rejected`,** the form stays open with the action's message shown verbatim, for example when the step closed while you were typing.
- Empty text is allowed, as it is in `wf answer`.

## Tests

- `App#update` covers the whole form: open, pick an exit, type, submit, cancel, and a rejection kept on screen.
- Submitting through the TUI appends the same event `wf answer` would (reuse iteration 03's equivalence check).
- A read-only entry never opens the form.

## Done when

The owner answers a real `wf run gated …` approve step from `wf tui`, the run moves on, and `rake test` passes.
