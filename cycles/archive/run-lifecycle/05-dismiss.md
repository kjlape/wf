# 05: `wf dismiss`

Status: done (r-d3a9).

## Goal

The owner can say "I have dealt with this blocked run" once, and the inbox stops listing it. Today every run whose log ends `blocked` stays in `wf inbox` and the TUI forever. `wf clean` (03) does not help, because it keeps the log, and the log is what the inbox reads. r-aee7 is the first real case: its deliver was refused because master had moved, the owner delivered it by hand, and the run still shows as blocked.

The log keeps saying what happened. `wf status`, `wf show` and `wf runs` still say `blocked`, with the same reason. Only the inbox, which lists what needs the owner, drops it.

## Behavior

- **`wf dismiss <run> [text]`** appends one owner-signed event to that run's own log:

  ```
  type: run.dismissed   author: owner   payload: { note_ref }   (+ key_id, sig)
  ```

  `note_ref` is a blob of the text, or `""` when there is none, for "delivered by hand at 6f05b99" and the like. It signs like `wf answer` does (`Store#append(..., signer:)`), so the signature covers the seq and the run, and a copy in another run or at another seq fails.
- **Refusals record nothing.** They use `WritePath`'s codes and its message style:
  - no run id given: usage, `ENV_MISSING` (64);
  - no owner key: `wf: there is no owner key. Run: wf owner init`;
  - no such run: `BAD_STATE`;
  - the run has not ended blocked: `wf: run <run> is <state>, not blocked; only a blocked run can be dismissed.` (`BAD_STATE`). This covers running and stale runs (a stale run may be resumed one day, roadmap item 7) and runs that ended `done` (the inbox never lists those);
  - the run bound no owner key (its workflow has no `human :owner`): `wf: run <run> has no owner key bound, so a dismissal could not be verified.` (`BAD_STATE`). See decision D;
  - your key is not the bound key: the same message as `wf answer` (`NOT_ALLOWED`);
  - already dismissed: `wf: run <run> was already dismissed at #<seq>.` (`BAD_STATE`).
- **No lock is needed.** The run has ended, so no runner writes to its log, and `Store#append` already takes the log's own flock. A dismissal works while another run is live. It does not go through `not_live_reason`.
- **The fold.** In `Projection.apply!`, an owner `run.dismissed` that is verified and comes after the run's `run.ended` with `cause: blocked` sets `s.dismissed = { seq:, note_ref: }`. Only the first one counts. Anything else is an anomaly and is ignored: unsigned or wrongly signed, before the run ended, in a run that did not end blocked, a second dismissal, or any non-owner author. The fold no longer reports owner events other than `step.reported` as "may not write". `state`, `blocked_reason` and `halt_message` do not change.
- **The views.**
  - `Views::Inbox.entry` returns nil for a blocked run that has `dismissed`, so it disappears from `wf inbox` and the TUI's inbox.
  - `wf show` adds a `dismissed: #<seq> <age> ago  <first line of the note>` line under `blocked:`.
  - `wf status` and `wf runs` are unchanged.
- **Usage text:** add `wf dismiss <run> [text]` to `CLI::USAGE`, and add a README paragraph next to the inbox's.

## Tests

- The action, with a temporary store, fake logs and a generated owner key:
  - A blocked run with a bound owner: dismissing it appends one `run.dismissed` whose signature verifies, `wf inbox` no longer lists it, and `wf status` still says `blocked` with the same reason.
  - It works while a different run holds the lock.
  - Each refusal above prints its message, returns its code, and leaves the log byte for byte the same: running, stale, `done`, no bound owner, the wrong key, no key, a second dismissal, a missing run.
- The fold, with hand-written logs:
  - an unsigned `run.dismissed`, one signed by another key, an agent-authored one and one before `run.ended` are each an anomaly, and the run still shows in the inbox;
  - a valid one followed by a second gives `dismissed.seq` of the first, and the second is an anomaly.
- `wf show` prints the `dismissed:` line with the note.
- `test/tui_*`: a dismissed run is not on the inbox screen.
- AT-1 to AT-7 pass unchanged. No AT run is dismissed, and the runner writes no new events.

## Done when

`wf dismiss` hides a blocked run from the inbox and the TUI, the log still says why the run blocked, and `rake test` passes. Quote `wf inbox` before and after in the result, from a temporary store, not this repo's `.wf/`. The owner then dismisses r-aee7 and 04's run by hand, and closes the cycle in `00-overview.md` and `ROADMAP.md`.

## Decision for the owner

### D. Blocked runs with no bound owner key (non-blocking)

Only runs whose workflow declares `human :owner` bind a key (`principal.bound`), and a dismissal is verified against that key. In this repo every workflow declares one, and the unbound runs in `.wf/runs/` all ended `done`. But a workflow with no owner step that ends blocked could not be dismissed.

- **D1 (recommended for now): refuse it**, with the message above. Nothing in this repo hits it.
- **D2: the runner binds the owner key whenever one exists**, even without `human :owner`. This adds a `principal.bound` to every run, which changes ATs that pin a log with no owner, so the AT rule applies. Leave it for later.

Owner:
