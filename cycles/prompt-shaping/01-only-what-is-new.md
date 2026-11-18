# 01: only what is new

Status: proposed.

## Goal

A turn typed into a tab that already has the run's earlier results does not send them again. In r-2d68, dev's seventh prompt was 23 KB, nearly all of it results dev's tab had already been sent. After this iteration, a reused session's `## Earlier steps` lists only what has happened since its last turn (decision A1).

## Behavior

- **`Runner#earlier_steps(role:)`** returns the completed steps this role's session has not been shown, oldest first, in the shape it has now (`{step:, exit:, text:, path:}`):
  - With no session yet for the role (its first turn, a new tab), or no earlier `turn.started` for this session: every completed step, as now.
  - Otherwise: the accepted `step.reported` events after this session's latest `turn.started`, minus the ones reported by this role. The session is the role's last `session.opened`. A `turn.started` before it belongs to an older tab and does not count.
  - It is worked out from the log through the projection, never kept in the runner's memory, so a resumed run gets the same answer.
- **`Render.turn`** gets `fresh:` (true when the list is the whole run). The section header is `## Earlier steps` when fresh and `## Earlier steps (new since your last turn)` when not. When not fresh it adds one line under the header: `Results you were shown before are not repeated; wf show $WF_RUN lists them all.` The `$WF_BASE` line is shown only when fresh, since the tab already has it.
- **The section is left out** when the list is empty, as it is now for a first step. A reminder turn (`Render.reminder`) is unchanged.
- The owner's prompts and script steps are unchanged.
- **LEAKS §13** gets an addendum: what a reused session is shown and why. DECISIONS gets the rule.

## Tests

- `Runner#earlier_steps(role:)`, against logs built in the test:
  - first turn of a role: all completed steps;
  - dev builds, review approves, verify fails, dev builds again: dev's second build shows `review` and `verify` only, not its own `build`;
  - a role whose tab was replaced (a second `session.opened`) shows all, then only new ones;
  - a rejected report is never shown (as now).
- `Render.turn`: the header and note for `fresh: false`; no base line when not fresh; byte-for-byte the current output for `fresh: true`.
- **AT-9: a reused session is not sent repeats.** Workflow: `build` by dev, `review` by reviewer (`[:approve, :changes]`), looped as AT-7 does. Round 1: dev done "First try."; reviewer changes "Name it better."; round 2: dev's prompt includes "Name it better." and does not include "First try."; dev done "Renamed."; the reviewer's second prompt includes "Renamed." and does not include "Name it better." (`prompt_includes` / a new `prompt_excludes`). Projection `state: done`.
- AT-1 to AT-8 pass unchanged.

## Done when

A reused session's prompts carry only new results, AT-9 passes, LEAKS and DECISIONS say so, and `rake test` passes.
