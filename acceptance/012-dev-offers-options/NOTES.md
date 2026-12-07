# AT-12: dev offers options, the owner picks one

Breadcrumb for cycle structured-questions 02. As AT-8, but dev asks with
two options (`wf ask --option "Spaces: matches the repo" --option "Tabs:
matches .editorconfig" "Tabs or spaces?"`), so `question.asked` carries
`options: [{label, description}]`.

The owner picks the second with a note, as `wf reply --pick 2 "and fix
.editorconfig"` does: the harness plays `{reply: {pick: 2, text: ...}}`
through `Actions::Reply.call(pick:)`, which resolves the number to the
option's label and appends a signed `question.answered{question, text_ref,
pick: "Tabs"}`; the note is the text.

The runner delivers `Render.answer` with the question's options and pick:
under `## The owner's answer` and the question, `picked: Tabs`, then
"The owner picked option 2: Tabs (matches .editorconfig)." and "Their note:
...". dev reports `done` in the same turn: one `turn.started`, `turns: 1`.

AT-8, a question and reply without options, writes exactly the events it
wrote before this cycle.
