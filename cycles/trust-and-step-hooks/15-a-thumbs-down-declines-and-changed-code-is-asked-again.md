# 15: a 👎 declines, and what changed is asked again

Status: not started.

- **Depends on:** 14. **Parallel with:** 16, 17. **Lane:** G.
- **Size:** M, est ~135 LOC (bottom-up ~90 × 1.5). **Axis:** business rule.
- **Files:** `lib/wf/hooks/kinds/trust.rb`, `lib/wf/waiting.rb` (`resend`), README. Tests: new `test/hooks_trust_decline_test.rb`.

**Job:** When the owner 👎s a trust request, its runs never start and aren't asked about again; and when what they read is no longer true, they get a new request instead, observed via the item's closing comment and the new item.

## Behavior

- **👎:** the request's waiting runs become `declined`, and it closes: `Declined via github (octocat). Nothing was trusted or started.` (another hook's: `Declined via fizzy. ...`). Only this project's. It needs neither the post check nor a daemon. Declined runs never start by themselves, even when the code is trusted later; refused again, they get 08's line. A different run of the same code opens a new request.
- **Resend.** Closing one request and opening another with its waiting runs, each under the code its directory has **now**:
  - a 👍 on changed code: `Out of date: the workflow changed after this was sent. Nothing was trusted or started. A new request follows.` A run whose code is now one the owner already trusts isn't asked again: if that's all of them, `Out of date: the workflow changed after this was sent, to a version you already trust. Nothing was started; run it again in wf.`
  - a 👍 where a post was edited or deleted: `Edited: a post here was changed or deleted after wf sent it. Nothing was trusted or started. A new request follows.`
  - a run refused at newer code in the same directory (08): the old request's runs of that directory move too, and a request left with none closes as out of date.
  - the code now in place was trusted in wf: out of date, to a version already trusted.
  An edit to the workflow alone does nothing.
- The new request's 7 days start when it's sent. The run just typed is named first.

## Tests first

`test/hooks_trust_decline_test.rb`: `test_a_thumbs_down_declines_every_run_waiting_on_the_request`, `test_the_earlier_of_a_thumbs_up_and_a_thumbs_down_counts`, `test_declined_runs_are_not_asked_about_again_and_never_start`, `test_another_run_of_declined_code_is_asked_about`, `test_declining_leaves_another_projects_request_open`, `test_a_decline_needs_no_daemon_and_no_post_check`, `test_a_thumbs_up_on_changed_code_closes_and_asks_again`, `test_changed_to_code_already_trusted_closes_and_starts_nothing`, `test_an_edited_post_closes_and_asks_again`, `test_a_refusal_at_newer_code_moves_the_waiting_runs`, `test_runs_in_checkouts_that_differ_split_between_starting_and_a_new_request`, `test_an_edit_alone_changes_nothing`, `test_a_second_hooks_item_closes_too`, `test_a_thumbs_down_means_nothing_on_a_question_or_a_step`.

## Done when

Each closing comment above is posted in its case by the fake adapter, and a declined run never starts; `rake test` passes.

## Decisions (made while building)

None yet.

## Deployment

Not applicable.
