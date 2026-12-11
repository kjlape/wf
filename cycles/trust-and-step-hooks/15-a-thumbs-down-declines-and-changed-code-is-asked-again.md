# 15: a 👎 declines, and what changed is asked again

Status: done (2026-12-11). Choices made while building are under Decisions, below.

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

## Strings to show the owner before this merges

Why a held 👍 was dropped (after `held answer dropped: `): `the request was declined via github`, `the workflow changed`, `a post was changed or deleted`. Why a 👍 that would ask again doesn't: `asked again 10 times within a week already`.

## Decisions (made while building)

- **At most 10 requests a week, per state root, are sent in place of others,** so neither an adapter whose posts never read as sent, nor an agent that goes on editing the workflow and running it, floods the tracker. Only those that had gone out count. After that a refused run that would be one more gets 08's `10 runs are already waiting ...`, and a 👍 that would ask again changes nothing; a 👎 still declines. 08's ten waiting runs no longer stop that agent, as its run moves instead of adding up.
- **A run that moves back** to a request still open is the one it was there, with its id, so going back and forth adds no comments.
- **"The code now in place was trusted in wf"** means trusted since the request was opened. Code trusted before that may be another branch, checked out for a moment; that's an edit alone.
- **A request that can't be asked anew stays open:** its code can't be read, or its runs were declined at the code there is now. A 👍 on it does nothing.
- **An edited post over code that's trusted already** closes as out of date, to a version you already trust: nothing new follows.
- **A run in a request that closes, whose own code can't be read,** isn't asked about again unless it's typed again.
- **The code is trusted under the waiting store's lock,** if the request is still open, and a decline looks under that lock whether it's trusted. So of a 👍 and a 👎 read by two hooks at once one counts, whole. An approval that died before it trusted the code can be declined.
- **A 👎 while a run is being started** waits for the next pass. So no run goes back to waiting in a request that's declined.
- **Runs at newer code move before the approved code is trusted,** in every project. One whose file changes after that only says it didn't start.
- **A run refused at newer code that's one of ten waiting** isn't an eleventh.

For 18: on a second hook's item `Edited: a post here ...` is said of a post on the first's.

## Deployment

Not applicable.
