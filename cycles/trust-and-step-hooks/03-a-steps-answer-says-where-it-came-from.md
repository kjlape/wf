# 03: a step's answer says where it came from, and can't land on a later visit

Status: done (built 2026-12-11; `rake test` passes under C.UTF-8 and C; `wf status` prints nothing new, see Decisions).

- **Depends on:** none. **Parallel with:** 01, 02 (wave 0). **Lane:** C (event).
- **Size:** S, est ~80 LOC (bottom-up ~53 × 1.5; analogue: inbox-hooks 04). **Axis:** data variant.
- **Files:** `lib/wf/actions/answer.rb`, new `lib/wf/actions/via.rb` (moved from `actions/reply.rb`), `lib/wf/actions/reply.rb`, `lib/wf/projection.rb`, `lib/wf/views/run.rb`, `LEAKS.md` (§26). Tests: new `test/answer_via_test.rb`, `test/projection_test.rb`, `test/run_view_test.rb`.

**Job:** When an owner step was answered from GitHub, the owner reading `wf show` sees by whom and through what, observed via `via github (octocat)` beside the step's exit; and an answer meant for one visit to a step is refused at the next, observed via the log.

## Behavior

- **`Actions::Answer.call(..., via: nil, turn: nil)`.** `via` is `{hook, author, url}`, checked as `Reply.via_payload` (`actions/reply.rb`), which moves to one shared place. It goes in the signed `step.reported` payload; without it the payload is exactly today's. `turn` is the event id of the runner's `turn.started` for this visit, the last one in the log, as `Views.waiting_on_owner` finds it (`views/support.rb:38`). If that's no longer the open turn, the answer is refused: `wf: step approve is no longer waiting for that answer in run r-3f2a.` With `turn`, the append is `after:` the log that was checked (`store.rb:100`) and retries on `Store::Moved`, as `Reply` does (`actions/reply.rb`).
- A resumed or detached run keeps its open turn (no second `turn.started`: `executors/human.rb`), so the same visit keeps its id.
- **The fold** keeps `via` in `report` and `completed` (`projection.rb:131`, `:278`). An owner's `step.reported` with a malformed `via` is an anomaly and ignored, as for `question.answered` (`:215`). An agent's `via` is ignored.
- **Showing it:** the step's row in `wf show`, `wf status` and the TUI's run view, in `Views.via`'s words.
- **LEAKS §26:** `step.reported` carries an optional `via`, as §25 does for questions.

## Tests first

- `test/answer_via_test.rb`: `test_an_answer_with_via_signs_it`, `test_an_answer_without_via_writes_todays_payload`, `test_an_answer_for_an_earlier_visit_is_refused`, `test_an_answer_for_the_open_visit_is_taken_after_a_resume`, `test_a_log_that_grew_meanwhile_is_checked_again`, `test_a_via_without_a_hook_or_an_author_is_refused`.
- `test/projection_test.rb`: `test_a_malformed_via_on_an_owners_report_is_an_anomaly`, `test_an_agents_via_is_ignored`.
- `test/run_view_test.rb`: `test_a_step_answered_through_a_hook_says_so`.

## Done when

A step answered with `via` shows `via github (octocat)` in `wf show`; answering with an earlier visit's `turn` records nothing; every test in `test/answer*_test.rb` and the acceptance tests pass unedited; `rake test` passes.

## Decisions (made while building)

- **`via` is in the exit's cell** of the step's row (`approve  via github (octocat)`), not at the row's end, where a narrow terminal would cut it.
- **The row reads the fold's `via`**, never the payload's, so one an agent wrote isn't shown.
- **A refusal names the visit's step**, not the one the run has moved on to. A visit still open in a paused or stale run gets today's refusals ("it is paused", "is not live"), not "no longer waiting".
- **Open: `wf status` has no step rows**, so there is no row to put `via` in. Left as it was; whether it should say it, and where, is the owner's to say.

## Deployment

Not applicable. Old logs fold as before; an older wf ignores the extra key.
