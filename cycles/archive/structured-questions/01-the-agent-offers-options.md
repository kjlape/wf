# 01: the agent offers options

Status: done (2026-12-07). `rake test`: 1161 runs, 0 failures. Choices made while building are under "Decisions (made while building)" below.

- **Depends on:** none. **Parallel with:** none (wave 0).
- **Size:** S, est ~120 LOC (bottom-up ~80 × 1.5; analogue ab1a697, ask-the-owner 01's write path and reply, 144). **Axis:** data variant (a question with options).
- **Files:** `lib/wf/write_path.rb` (`ask`, `record_question`), `lib/wf/projection.rb` (`ask!`), `lib/wf/views/support.rb` (`Asked`, `asked_of_owner`), `lib/wf/views/inbox.rb` (`Entry`, `block`), `lib/wf/views/run.rb` (`Question`, `question`, `question_rows`, `question_text`), `lib/wf/cli.rb` (USAGE line for `wf ask`), `test/support/acceptance.rb` (the ask lambda), README, LEAKS.
- **Decided before this slice starts** (overview, "Decided" 1, 2, 5, 7, 8, 9): options inline on `question.asked`; the label rules; the em dash separator; refusals exit 66, each saying what was wrong.

**Job:** When an agent asks a question that is a choice, it passes the choices with `--option`, and the owner sees them numbered under the question, observed via `wf inbox` and `wf show <run>`.

## Goal

The agent's half of the pitch's first section and the owner's first look at it. Options are recorded once, validated once, and every view reads them from the projection. A plain `wf ask` and its events are unchanged.

## Behavior

- **`wf ask [--option "<label>[: <description>]"]... "<question>"`.** Repeated `--option` flags anywhere among the question's words (overview decision 19, made after this slice; it was "before the question's words"); `--` ends the flags. Text before the first `: ` is the label, the rest the description (optional). Labels and descriptions are stripped.
- **Refused, with nothing recorded,** before any other check that records (the same place as the empty-question check, `write_path.rb:78`):
  - exactly one option;
  - more than 4 options (owner decision 1);
  - an empty label;
  - two options with the same label, ignoring case (decided 7);
  - a label `other`, any case (reserved, owner decision 2);
  - a label over 40 characters, a digit-only label, or a newline in a label or description (decided 7).
  Each refusal says what was wrong and ends `wf: nothing was recorded.`, exit 66 (decided 9).
- **The event:** `question.asked` carries `options: [{label, description}]` (decided 5). Without `--option` its payload is exactly today's (`{step, turn, text_ref}`): no new key.
- **Projection** (`ask!`): `State#question` gains `options` (an array of `{label, description}`, or `[]` when the event has none). Nothing else changes; `closed_question` keeps them.
- **Views:**
  - `Views::Asked` and `Views::Inbox::Entry` gain `options`; `asked_of_owner` fills it.
  - `wf inbox` lists the options under an `asked` entry, numbered from 1, between the question line and the reply line, as the pitch shows:
    ```
    asked    r-3f2a  build  dev (4m)  Tabs or spaces for the config file?
               1. Spaces — matches the rest of the repo
               2. Tabs — matches .editorconfig
             reply: wf reply --run r-3f2a "<text>"
    ```
    (The reply line is unchanged here; 02 decides what it says for a question with options.) An option without a description is its label alone.
  - `wf show` (`Views::Run.question_rows`) lists them the same way under its `asked:` row, so the TUI's run view gets them too (`frame.rb:214`); `question_text` (the pager) lists them under the question.
  - `wf status`'s one-line `asked:` (`Views.asked`) is unchanged.
- **Test harness:** the fake adapter's `ask` action accepts `options: [...]` and the ask lambda (`test/support/acceptance.rb:117`) passes them as `--option` arguments.
- **Docs:** README's `wf ask` paragraph and USAGE gain `--option`; LEAKS gets §23 for `question.asked`'s new field (02 adds the pick to it).

## Tests

- `test/ask_test.rb`: two options record the decided payload and print the event id; with and without descriptions; each refusal above records nothing and exits with its code; a plain `wf ask` records exactly today's payload.
- `test/question_projection_test.rb`: a question with options folds `options`; one without folds `[]`; an AT-8 log folds as before.
- `test/asked_inbox_test.rb`, `test/inbox_cli_test.rb`: numbered options under the entry; a question without options prints as today.
- `test/question_show_test.rb`, `test/tui_run_view_test.rb`: the options under the `asked:` row and in the pager text.
- AT-1 to AT-11 pass unchanged; `rake test` passes.

## Done when

In a run under the fake adapter, `wf ask --option "Spaces: matches the rest of the repo" --option "Tabs: matches .editorconfig" "Tabs or spaces?"` records a question whose options `wf inbox` and `wf show` list as `1. Spaces — ...` and `2. Tabs — ...`; `wf ask --option "Spaces" "..."` is refused with nothing recorded; AT-8 passes unchanged; `rake test` passes.

## Decisions (made while building)

- **An option without a description** is stored `{"label": "Tabs", "description": null}`: both keys always, so readers need not check for one. A description left empty after stripping (`"Tabs: "`) is null too.
- **Only `--option <spec>` pairs before the question's first word were options;** an `--option` later was part of the question, as the slice said. No `--` terminator was needed. *Superseded by overview decision 19:* `--option` is taken anywhere and `--` ends the flags. `--option` with no value is refused (66, `wf: --option needs "<label>[: <description>]".`).
- **Order of the checks:** after the env, the owner and the empty or oversize question, and before liveness and the open-question check, so every refusal of a bad set records nothing. Count first (one, then more than 4), then each option in turn (newline, empty label, over 40 characters, digits only, `other`, a description over `Store::INLINE_CAP`), then duplicates.
- **Refusal wording** (each `wf: <why>.` then `wf: nothing was recorded.`, exit 66): `one option; offer 2 to 4, or none`; `5 options; offer at most 4`; `option 1 has an empty label`; `options 1 and 2 have the same label (tabs)` (the label lower-cased); `option 2 is labelled "Other"; other is reserved for answering outside the options`; `option 1's label is 41 characters; the limit is 40`; `option 1's label "2" is only digits; wf reply --pick takes a number as the option's place`; `option 1 has a newline; keep a label and its description on one line`; `option 1's description is 4097 bytes; the limit is 4096`.
- **Layout:** the inbox indents the numbered lines two past its detail column (as the pitch shows); `wf show` and the TUI's run view two past `asked:` (six spaces); the pager two spaces, right under the question and before the answer. In the run view they are lines, not rows: the selection still moves from the last step to the question row and no further. `Views.option_lines` makes the numbered lines for all three.
- **The fake adapter's `ask`** takes `options:` as a list of `--option` specs (`["Spaces: why", "Tabs"]`); the harness's ask lambda now takes `(env, text, options)`.

## Deployment

Not applicable: a local CLI change. A question with options can be answered with a plain `wf reply` until 02 lands; the agent gets today's `## The owner's answer`.
