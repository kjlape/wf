# 05: the remote item closes when the question ends

Status: not started.

- **Depends on:** 02. **Merges after:** 03 (both touch `hooks/pass.rb` and `hooks/state.rb`; see the overview's "Where lanes collide"). **Parallel with:** 03, 07, 09, 10, 11, 12 (wave 2). **Lane:** A.
- **Size:** S, est ~105 LOC (bottom-up ~70 × 1.5: outcome derivation ~40, the close phase ~20, state ~10; analogue: ask-the-owner 02's reply without `--run`, 44, plus a pure function). **Axis:** workflow step (closing).
- **Files:** new `lib/wf/hooks/outcome.rb`, `lib/wf/hooks/pass.rb` (close phase), `lib/wf/hooks/state.rb` (`closed_at`), README (its subsection). Tests: new `test/hooks_close_test.rb`.
- **Decided before this slice starts** (overview P4; open items O4 and O5's defaults).

**Job:** When a question ends, however it ends, the owner looking at GitHub or Fizzy sees its item closed with a comment saying how, so an open item always means "needs you", observed via the fake adapter's `close` requests and their `outcome.text`.

## Goal

Pitch decision 12. The remote side never invites an answer that will not land.

## Behavior

- **`Hooks::Outcome.for(events, question_id, refusal:)`**, pure, from the run's log: `nil` while the question is open and unanswered (or its run is stale or paused with the question still open: O4); else `{kind, text}`:
  - answered with `via`: `answered_remote`, `Answered via github (octocat): picked Spaces.` (or `: <first line of the text>`);
  - answered without `via`: `answered_local`, `Answered in wf: picked Spaces.`;
  - closed unanswered by `step.entered`: `step_ended`, `Closed: step build ended before an answer.`;
  - closed by `run.ended`: `run_ended`, `Closed: the run ended (<state>).`;
  - with a stored `refusal` (03): `refused`, `Not recorded: <refusal>; answer with wf reply once the run is live.`
- **The close phase** (after poll): each open item with an outcome gets one `close` call with `item: {key, ref}, outcome`; success sets `closed_at`. A closed item is never sent to `poll` again, so later remote replies are ignored (decision 12). A `close` failure is the hook failing (02's fields) and is retried next pass. An item whose run's log can't be read is left for the next pass.
- `wf hooks poll` prints `closed N` in its per-hook line.

## Tests

`test/hooks_close_test.rb` (fake adapter, fake-agent runs): the outcome text for each kind; a local `wf reply` closes the item next pass with `answered_local`; a step ending closes it with `step_ended`; a run ending with `run_ended`; a stored refusal with `refused`; a stale run's open question is not closed; a closed item is not polled again; a failing `close` is retried.

## Done when

After the owner answers with `wf reply`, the next `wf hooks poll` sends one `close` with `Answered in wf: picked Spaces.`, a question whose step ended is closed with `Closed: step build ended before an answer.`, the item is never polled again, and `rake test` passes.

## Deployment

Not applicable: a local change.
