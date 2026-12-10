# 02: the owner picks an option

Status: done (2026-12-07). `rake test`: 1193 runs, 0 failures, 1 error that is not this slice's (`DaemonCliTest#test_start_without_a_unit_starts_a_detached_daemon_that_status_finds`, which errors the same on 01's last commit in the builder's sandbox). Choices made while building are under "Decisions (made while building)" below.

- **Depends on:** 01. **Parallel with:** 04 (wave 1; 04 merges after this one).
- **Size:** S, est ~130 LOC (bottom-up ~85 × 1.5; analogues ab1a697, 144, and 5084c7c, 44: `wf reply`'s parsing, `Actions::Reply` and its "name one" listing). **Axis:** operation (answering by pick).
- **Files:** `lib/wf/reply.rb` (`reply`), `lib/wf/actions/reply.rb` (`call`, `reply`, `asked_run`), `lib/wf/projection.rb` (`answer!`), `lib/wf/render.rb` (`answer`), `lib/wf/executors/agent.rb` (`deliver`), `lib/wf/views/support.rb` (`asked`), `lib/wf/views/inbox.rb` (`reply_line`), `lib/wf/views/run.rb` (`Question`, `question`, `question_rows`, `question_text`), `lib/wf/cli.rb` (USAGE line for `wf reply`), `test/support/acceptance.rb` (the fake owner's `reply` action), new `acceptance/012-dev-offers-options/`, README, LEAKS §23.
- **Decided before this slice starts** (overview, "Decided" 2, 4, 6, 9 to 13): the pick recorded as its label; refusals exit 66 (unknown pick) and 67 (`--pick` without options); the two-line reply hint; `picked:` in `wf show`, its pager and `wf status`; `--run`/`--pick` in either order; the text the agent receives for a pick.

**Job:** When an agent's question has options, the owner answers with `wf reply --pick 2` (or a label, with an optional note) and the agent's next message names the option picked, observed via `wf show <run>` (`picked: Tabs`) and the text typed into the agent's tab (AT-12's `prompt_includes`).

## Goal

The owner's CLI half of the pitch's second section and the pick half of its third. The pick is resolved once, in `Actions::Reply`, which the TUI (04) calls too.

## Behavior

- **`wf reply [--run <id>] --pick <n|label> [note]`.** `<n>` is 1-based; a label matches the full label, case-insensitive, no prefix (owner decision 4). The words after it are the note, optional. `Reply#reply` parses `--pick`; `Actions::Reply.call(store:, run:, text:, key:, pick: nil)` resolves it against the open question's options and records it.
- **Refused, with nothing recorded:**
  - `--pick` on a question without options (a plain `wf reply` works there as today);
  - `--pick other` (any case; owner decision 2: answer outside the options with a plain `wf reply "<text>"`, which the refusal says);
  - a number outside 1..n, or a label that matches no option (the refusal lists the options);
  - `--pick` with no value.
  All of today's refusals (no open question, closed, wrong key, dead run, already answered) come first, as today.
- **A plain `wf reply <text>`** on a question with options is an answer outside the options: recorded as decided, refused when empty as today.
- **The event:** `question.answered` carries the pick as decided. A plain reply to a question without options writes exactly today's payload.
- **Projection** (`answer!`): `State#question` gains `pick` (the picked label, or nil); a pick that names no option of the open question is an anomaly, as an answer to the wrong question is.
- **Delivery:** `Executors::Agent#deliver` passes the question's options and pick to `Render.answer`. For a pick, the agent receives the decided text naming the chosen option (and its description, as decided) and the note if there is one. A reply to a question without options is delivered exactly as today. (A plain reply to a question with options is delivered as today until 03.)
- **Views:**
  - `picked: <label>` (or `picked: other` for a plain reply to a question with options) where the owner decision puts it among `wf show`'s question row (`question_rows`, so the TUI's run view too), its pager text (`question_text`) and `wf status`'s `asked:` line (`Views.asked`).
  - The inbox's reply line for a question with options, and the "name one" listing of `wf reply` without `--run` (`actions/reply.rb:79`), as decided.
- **Test harness:** the fake owner's `reply` action takes `pick:` (`{reply: {pick: 2, text: "..."}}`).
- **AT-12: dev offers options.** Workflow as AT-8. dev: busy, ask "Tabs or spaces?" with options `Spaces: matches the repo`, `Tabs: matches .editorconfig`, idle; owner (`on_question`): reply pick 2, text "and fix .editorconfig"; dev's next prompt includes the picked label and the note (`prompt_includes`); dev: busy, done, idle. Expected events: `question.asked` with options, a signed `question.answered` with the pick, `question.delivered`, the accepted `step.reported`; one `turn.started`, no `no_result`. Projection: `state: done`.
- **Docs:** README's `wf reply` paragraph and USAGE gain `--pick`; LEAKS §23 gains the pick.

## Tests

- `test/reply_test.rb`: `--pick 2`, `--pick tabs`, `--pick Tabs "note"`, with and without `--run`; each refusal above records nothing; a plain reply to a question with options records no pick; a plain reply to one without options records today's payload.
- `test/answer_action_test.rb` or a new `test/reply_pick_test.rb`: `Actions::Reply.call(pick:)` resolves numbers and labels and refuses as above (the TUI's path).
- `test/reply_among_runs_test.rb`: the "name one" listing for a question with options.
- `test/question_projection_test.rb`: a pick folds; a pick naming no option is an anomaly; an AT-8 log folds as before.
- `test/render_ask_test.rb`: `Render.answer` for a pick, with and without a note; without options it is today's text, byte for byte.
- `test/question_show_test.rb`, `test/tui_run_view_test.rb`: `picked:` shows where decided.
- AT-12 passes; AT-1 to AT-11 unchanged; `rake test` passes.

## Done when

`wf reply --pick 2 "and fix .editorconfig"` on a question offering Spaces and Tabs records a signed answer whose pick is Tabs, `wf show` displays `picked: Tabs`, the text typed into the fake agent's tab names Tabs and the note, `wf reply --pick other "x"` and `--pick` on a question without options are refused with nothing recorded, AT-12 passes and `rake test` passes.

## Decisions (made while building)

- **A pick without a note** still records `text_ref`, of an empty blob, so every reader that takes `answer_ref` to mean "answered" is unchanged. The payload is `{question, text_ref, pick}`; a plain reply's stays `{question, text_ref}`.
- **Resolving `pick:`** (`Actions::Reply.resolve`): an Integer or a digit string is a 1-based number (digit-only labels are refused by 01, so it is never a label; `02` is 2); anything else is a full label compared with `casecmp?`. The event records the agent's own label. The fold's question carries `pick: nil` from the ask on.
- **Order of the checks:** today's refusals first; the empty-answer check applies only without a pick, the size check to the note too; the pick is resolved last, after liveness.
- **Refusal wording and codes:** `wf: the question in run r-1 offers no options to pick; answer it with wf reply --run r-1 "<text>".` (67); `wf: other is not an option to pick; to answer outside the options, run wf reply --run r-1 "<text>".` (66); `wf: --pick needs an option's number or label.` (66, also for `--pick` with no value on the CLI); `wf: no option 3; the options are:` (or `no option "Tab"`) then the numbered options indented two spaces (66). Each ends `wf: nothing was recorded.`
- **The CLI's note:** with `--pick` and no note words, `wf reply` reads stdin when it is not a terminal, as a plain reply does; nothing there is no note.
- **The delivered pick:** `picked: <label>` is the first line of the answer, under `## The owner's answer` and `You asked:`; then `The owner picked option N: <label> (<description>).` (no parentheses without a description), then `Their note: <note>` on one line when there is one.
- **`picked:` shows once the question is answered**, before delivery too (`asked: …  answered  picked: Tabs`; `…, answered, not yet delivered, picked: Tabs`). `wf show`'s header `asked:` line is `wf status`'s, so it shows there too. `Views.picked(question)` gives the label, `other`, or nil; `Views::Run::Question` gains `picked` (that display value).
- **The pager:** `The owner picked: Tabs`, then `Their note:` and the note on its own lines if there is one; for other, `The owner picked: other` then `The owner's answer:` and the text.
- **`wf reply`'s "name one" listing** for a question with options: its `--pick <n> ["<note>"]` command in the command column, and under it `      or: wf reply --run <run> "<text>"`; `Views::Inbox.reply_commands` makes the commands for both the listing and the inbox.
- **Tests for the run view's `picked:`** went in `test/tui_run_view_test.rb` (on `Views::Run.question_rows`/`question_text`), not `test/tui_reply_test.rb`, which 04 is changing.

## Deployment

Not applicable: a local CLI change. Runs already open when wf is upgraded keep working: their questions have no options, so nothing they record or display changes.
