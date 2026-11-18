# 02: read it all

Status: not started.

## Goal

The owner can read any prompt in full before answering it, and any blocked run's text in full, without leaving the TUI. The gate step asks the owner to read a diff of up to 200 lines before `merge`, and today the form shows only what fits.

## Behavior

- **From the answer form**, `ctrl-o` opens the form's question in the pager, titled `<run>  <step>  question`. Esc returns to the form with the typed text, the chosen exit and any rejection message as they were. `ctrl-o` is a key `Input` maps (`:open`). Text typed in the form never contains it.
- **The form says when the question is cut.** When the question does not fit the space the form gives it, its last visible line is `[ctrl-o reads all <n> lines]`, and the form's help line includes `ctrl-o read all`.
- **Enter on a blocked inbox entry** opens the pager with the run's blocked text: its halt message, or its last result, which `Views::Inbox.blocked_text` already chooses. The title is `<run>  <step>  blocked: <reason>`. Today Enter only gives a notice. Esc returns to the inbox. A blocked run with no text keeps today's notice.
- **The pager** is today's (`App::Pager`). Only where it returns to on Esc is new: the form, the inbox, or the run view, as it was opened.
- **README**: `ctrl-o` and Enter on a blocked entry.

## Tests

- App: `ctrl-o` in the form opens the pager with the full question, and Esc restores the form with its text, exit choice and message. Enter on a blocked entry opens the pager with the blocked text, and Esc goes back to the inbox. A blocked entry with no text gives the notice.
- Frame: a form whose question is longer than its room ends with the `[ctrl-o reads all <n> lines]` line, and one that fits does not.
- Input: `ctrl-o` maps to `:open`.
- AT-1 to AT-8 pass unchanged.

## Done when

A gate step's full diff and a blocked run's full text can be read in the TUI, and `rake test` passes.
