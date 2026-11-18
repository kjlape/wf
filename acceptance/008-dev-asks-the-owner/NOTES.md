# AT-8: dev asks the owner mid-turn

Breadcrumb for cycle ask-the-owner 01. An agent that needs the owner's
decision runs `wf ask "<question>"`, which appends one agent-authored
`question.asked{step, turn, text_ref}` and returns at once. dev then stops:
its idle edge is not a missing result while the question is open and not yet
delivered, so the runner keeps watching the same turn (no reminder, no
`no_result`, and no turn timeout).

The owner answers with `wf reply --run <id> <text>` (`Actions::Reply`),
which appends a signed `question.answered{question, text_ref}`. The harness
plays the `owner:` script's `on_question:` entries through `Actions::Reply`
when a question opens, as `on_turn:` plays `wf answer`.

Once the question has an answer and dev is idle, the runner types
`Render.answer` into dev's tab and appends
`question.delivered{question, prompt_ref}`, recording what it typed as
`turn.started` records its prompt. dev then reports `done` in the same turn:
one `turn.started`, `turns: 1`.

The turn prompt offers `wf ask` only because the workflow declares
`human :owner`; AT-1 to AT-6 have none and their prompts are unchanged.
AT-7 has an owner and its prompts gained the line, which its
`prompt_includes` checks do not see.
