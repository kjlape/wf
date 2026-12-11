# 05: the remote item closes when the question ends

Status: built, the closing strings awaiting the owner's review (2026-12-10). **Not to merge until** the owner approves them (owner answer O5). `rake test`: 1400 runs, 0 failures.

- **Depends on:** 02. **Merges after:** 03 (both touch `hooks/pass.rb` and `hooks/state.rb`; see the overview's "Where lanes collide"). **Parallel with:** 03, 07, 09, 10, 11, 12 (wave 2). **Lane:** A.
- **Size:** S, est ~105 LOC (bottom-up ~70 × 1.5: outcome derivation ~35, the close phase ~20, dropping a held answer ~5, state ~10; analogue: ask-the-owner 02's reply without `--run`, 44, plus a pure function). **Axis:** workflow step (closing).
- **Files:** new `lib/wf/hooks/outcome.rb`, `lib/wf/hooks/pass.rb` (close phase), `lib/wf/hooks/state.rb` (`closed_at`), README (its subsection). Tests: new `test/hooks_close_test.rb`.
- **Decided before this slice starts** (overview P4; owner answers O4 and O5).

**Job:** When a question ends, however it ends, the owner looking at GitHub or Fizzy sees its item closed with a comment saying how, so an open item always means "needs you", observed via the fake adapter's `close` requests and their `outcome.text`.

## Goal

Pitch decisions 12 and 13 (its ending half). The remote side never invites an answer that will not land.

## Behavior

- **`Hooks::Outcome.for(events, question_id)`**, pure, from the run's log: `nil` while the question is open and unanswered, including while its run is stale or paused (O4: the item stays open); else `{kind, text}`. The texts below are placeholders: the builder drafts the final strings, lists them all in this file's Decisions, and **hands them to the owner for review before the slice merges** (O5):
  - answered with `via`: `answered_remote`, `Answered via github (octocat): picked Spaces.` (or `: <first line of the text>`);
  - answered without `via`: `answered_local`, `Answered in wf: picked Spaces.`;
  - closed unanswered by `step.entered`: `step_ended`, `Closed: step build ended before an answer.`;
  - closed by `run.ended`: `run_ended`, `Closed: the run ended (<state>).`
- **The close phase** (after poll): each open item with an outcome gets one `close` call with `item: {key, ref}, outcome`; success sets `closed_at`. A closed item is never sent to `poll` again, so later remote replies are ignored (decision 12). An item that held a `pending` answer (03) when its question ended is closed the same way, and the held answer is dropped and noted in `ignored` (`held answer dropped: <outcome kind>`). A `close` failure is the hook failing (02's fields) and is retried next pass. An item whose run's log can't be read is left for the next pass.
- `wf hooks poll` prints `closed N` in its per-hook line.

## Tests

`test/hooks_close_test.rb` (fake adapter, fake-agent runs): the outcome text for each kind; a local `wf reply` closes the item next pass with `answered_local`; a step ending closes it with `step_ended`; a run ending with `run_ended`; a stale or paused run's open question is not closed; an item holding a `pending` answer whose step ends is closed with `step_ended` and the answer is dropped and noted; a closed item is not polled again; a failing `close` is retried.

## Done when

After the owner answers with `wf reply`, the next `wf hooks poll` sends one `close` with the answered-in-wf outcome, a question whose step ended is closed with the step-ended outcome, the item is never polled again, a held answer whose question ended is dropped and noted, the owner has approved the closing strings, and `rake test` passes.

## Decisions (made while building)

- **The closing strings, as drafted for the owner's review (approval: pending).** All are constants in `lib/wf/hooks/outcome.rb`.

  | When | Kind | Comment |
  |---|---|---|
  | answered through this hook | `answered_remote` | `Answered via github (octocat): <answer>` |
  | answered through another hook | `answered_remote` | `Answered via fizzy: <answer>` |
  | answered with `wf reply` or in the TUI | `answered_local` | `Answered in wf: <answer>` |
  | its step ended unanswered | `step_ended` | `Closed: step build ended before an answer.` |
  | its run ended unanswered | `run_ended` | `Closed: the run ended (blocked) before an answer.` (or `done`, `error`) |

  `<answer>` is `picked Spaces.` for a pick (its note is not shown), else the answer's first line, with `…` when there is more or it is over 200 characters.

  The note for a dropped held answer, in `ignored` (so in `wf hooks`, after `ignored: octocat on <run>@<project>`): `held answer dropped: the question was answered in wf`, `held answer dropped: the question was answered via fizzy`, `held answer dropped: the step ended`, `held answer dropped: the run ended`.
- **Another hook's author is left out** of the comment: on Fizzy it is an email address, which would otherwise be posted on, say, a public GitHub issue.
- **The answer's first line is posted on the service,** also one given in wf, as "Behavior" above has it; the 200-character cut also keeps a long answer under a service's comment limit.
- **`Outcome.for(events, id, hook:, blob:)`** takes the item's hook and a blob reader besides the log, and watches the projection fold, so an earlier question of a step that asked twice still has its outcome. It also returns the dropped note.
- **The close phase is its own file,** `lib/wf/hooks/close.rb`, like `poll.rb`; `pass.rb` gains one call.
- **A refused close** (`{error}`) does not hold up the pass's other closes; the hook is failing once they are done. Any other failure (a crash, a timeout) stops the pass, as elsewhere.
- **The held answer is dropped only once its item is closed.** One the log shows was recorded (a pass cut short before it wrote the state) is cleared without a note.
- **`closed N`** shows in `wf hooks poll` only when N is not 0. The daemon's log does not count closes (`HooksLoop#did`): this slice does not say to.

## Deployment

Not applicable: a local change.
