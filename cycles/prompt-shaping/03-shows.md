# 03: `shows:`

Status: proposed.

## Goal

The workflow chooses what a turn shows. 01's default sends a reused tab only what is new, but "new" still includes every `pick_N`, every passing `verify_N` and every `deliver_N` line. The workflow's Ruby knows which results matter to the next turn, and already holds them as the values `step` returned. After this iteration it can say so: `step :review, by: :reviewer, shows: [build], ...` (decision C1).

## Behavior

- **`Result` gains `ref`**: the id of the accepted `step.reported` it was read from (`Runner#perform` has it as the outcome's `cause_ref`, or the report's id). `Result#==` and the struct's other fields are unchanged, so workflows that compare `exit` and `text` are unaffected.
- **`step` takes `shows:`** for agent and owner steps (`RunContext::OPTIONS`). It must be an array of `Result`s; each must be from this run (its `ref` is an accepted report in this log). Anything else is an error naming the workflow line: `step :review: shows: must be a list of results that step returned, got <inspect>`. `nil`s are not allowed, so a workflow writes `.compact` itself.
- **With `shows:`**, the turn's `## Earlier steps` lists exactly those results, in the order given, each by 02's rules. 01's default is not used, and the section is left out for `shows: []`. The header is `## Earlier steps (chosen for this step)`, with the base line when the run has a worktree. Without `shows:`, 01's default applies.
- **An owner step's prompt** gets the same section when it has `shows:` (the TUI and `wf inbox` show the prompt as recorded). Without it, an owner prompt is unchanged: it has no earlier steps today.
- **A `Result` inside a script's `input:`** (decision D) is written to the script's JSON as `{"step": ..., "exit": ..., "text_path": <blob path>}`. Other `input:` values are unchanged.
- **USAGE and README** document `shows:` with one example, and DECISIONS records the rules.

## Tests

- `RunContext#step`: `shows: [result]` accepted; `shows: "build"`, `shows: [:build]`, `shows: [nil]` and a `Result` with a `ref` from another run are refused with the message above, at the workflow's line.
- `Runner`: with `shows: [build]`, a reviewer's prompt lists `build` and not `verify`, even when `verify` is newer. `shows: []` leaves the section out. A step that ran twice: `shows:` with the first `Result` shows the first report's text, not the second's.
- An owner step with `shows: [review]` records a prompt that includes the review text.
- A script with `input: { review: review }` gets `{"input": {"review": {"step": "review", "exit": "approve", "text_path": "..."}}}`.
- AT-1 to AT-9 pass unchanged.

## Done when

A workflow can choose a turn's earlier results with `shows:`, the docs show how, and `rake test` passes.
