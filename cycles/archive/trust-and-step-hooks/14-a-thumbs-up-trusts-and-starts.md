# 14: a 👍 trusts the workflow and starts its runs

Status: done (2026-12-11). Choices made while building are under Decisions, below.

- **Depends on:** 09, 13. **Parallel with:** 16. **Lane:** G.
- **Size:** M, est ~150 LOC (bottom-up ~100 × 1.5). **Axis:** workflow step.
- **Files:** `lib/wf/hooks/kinds/trust.rb`, new `lib/wf/hooks/reactions.rb`, `lib/wf/hooks/poll.rb` (hand a kind the poll's `posts` and 👎s, if 01 left that out), `lib/wf/trust.rb` (the note), `LEAKS.md` (§27), README (the risk). Tests: new `test/hooks_reactions_test.rb`, new `test/hooks_trust_approve_test.rb`.

**Job:** When the owner 👍s a trust request from their phone, the refused run starts on their machine, observed via the run's log and `Approved via fake (octocat). Started run r-3f2a.` on the item.

## Behavior

- **`Hooks::Reactions.decide`**, pure: the earliest whitelisted 👍 or 👎 on the `react` comment. Reactions anywhere else, and comments, answer nothing; a whitelisted one elsewhere is noted once. On anyone else's, `not on the whitelist`. 👎s are returned here and acted on in 15.
- **Then, in this order, stopping at the first that fails:**
  1. **the daemon answers** (`Daemon::Client.running?`), else it's held as any answer is (following its author's latest choice), trusting nothing;
  2. **its posts still read as sent** (pitch decision 10): the poll's `posts` for this item are the item's kept ones, each and no fewer. If not: 15. If the poll didn't give them, or named the item in `errors`, nothing is done in this pass;
  3. **at least one waiting run's workflow is still the digest shown**, else: 15;
  4. under the waiting store's lock: the request is still open, and the digest trusted is **the one stored with the request**, never what is on disk now. The kept bytes must hash to it;
  5. the request is marked approved, with `via`; then `Trust#trust!` with the note `trusted <time> via github (octocat) <url>`; then `Waiting::Start` starts every run waiting on that code, in every project.
  A crash between any two leaves something a later pass finishes or a person can see; nothing starts twice.
- **Closing,** once no run is still `starting`: `Approved via github (octocat). Started run r-3f2a.`; through another hook `Approved via fizzy. Started run r-3f2a.`; `Approved via github (octocat), but the run didn't start: <reason>`; for another project's request with the same code `Approved on another project's request. Started run r-3f2a.`; and 13's several-run form.
- Runs whose directory has newer code move to a new request for that code (15's `resend`; until then they stay `outdated`).
- **LEAKS §27** is the pitch's text under "The risk, plainly", and the README says the same beside the setting.

## Tests first

- `test/hooks_reactions_test.rb`: `test_the_earliest_whitelisted_reaction_on_the_react_comment_wins`, `test_a_reaction_on_anything_else_answers_nothing_and_is_noted_once`, `test_a_comment_answers_nothing`, `test_one_not_on_the_whitelist_is_noted`, `test_a_reaction_taken_back_does_not_count`, `test_names_match_ignoring_case`, `test_an_item_without_a_react_comment_has_no_answer`.
- `test/hooks_trust_approve_test.rb`: `test_a_thumbs_up_trusts_the_code_shown_and_starts_the_run`, `test_every_waiting_run_starts_one_added_after_the_thumbs_up_included`, `test_the_same_code_in_another_project_starts_too_and_its_item_says_so`, `test_code_changed_since_is_neither_trusted_nor_started`, `test_a_file_changed_between_the_check_and_the_start_does_not_run`, `test_a_post_edited_or_deleted_stops_it`, `test_posts_that_could_not_be_read_stop_it_for_this_pass`, `test_an_item_too_long_can_never_be_approved`, `test_kept_bytes_that_no_longer_hash_to_their_digest_stop_it`, `test_two_hooks_thumbs_up_at_once_start_each_run_once`, `test_without_a_daemon_it_is_held_and_nothing_is_trusted`, `test_a_held_one_taken_back_trusts_nothing`, `test_a_run_that_cannot_start_is_said_and_the_others_start`, `test_the_trust_record_says_where_it_came_from`, `test_a_pass_killed_after_trusting_finishes_on_the_next`.

## Done when

With the fake adapter, a scripted 👍 starts the refused run with its own request, the item closes in the approved words, and a 👍 over an edited post or changed code trusts nothing; `rake test` passes.

## Strings to show the owner before this merges

The note for a reaction elsewhere: `only a 👍 or 👎 on "React here" counts`.

Also new, why a held 👍 was dropped (after `held answer dropped: `): `the workflow was approved via github`, `the workflow was approved on another project's request`, `the workflow was trusted in wf`, `the request expired`, `the project isn't where it was any more`, `its item was deleted`.

## Decisions (made while building)

- **A 👍 and a 👎 at one time: the 👎 counts.** Where the service doesn't say when (Fizzy), both can be timed by the poll that first saw them.
- **Names match ignoring the case of ASCII letters alone.** Other case foldings make one name of two (`ß` and `ss`, the Kelvin sign and `k`).
- **Two comments that both ask for the reaction** (the adapter says so) mean no answer: which is wf's can't be told.
- **An item can't ever be approved** if its adapter gave no fingerprint for the item, its "React here" or an added run's comment: an edit there would go unseen. Nothing says so but this.
- **An approval is `approved` on the request,** not `ended`, which would keep its runs from starting. The other requests for that code are marked too, naming this one. If the pass dies before the code is trusted, the mark does nothing, and the 👍 is read anew.
- **A pass cut short after trusting** is carried on by the next one's `update`, though the 👍 be gone by then, or by the daemon's own sweep (09).
- **A daemon that's stopping is no daemon:** the 👍 is held.
- **A hook that no longer sends trust requests** leaves a held 👍 held: it counts again once the hook sends them again, if it's still there.
- **An item left half made** (01's `unfinished`) was taken for sent, so it was never finished; nor closed till a week after. Fixed here: 13's `out?` asks `State#out`.

For 15: `record` gets a 👎 as `pick` `"decline"` and changes nothing; `undecided` marks where a 👎, an edited post (`as_sent?` false; nil is can't tell) and changed code (`current?` false) end up. A decline has to leave a request alone that's `approved` with its code trusted, and look again at `approved` under the store's lock. A later 👎 of a held 👍's giver replaces it.

For 18, beside what the owner accepted: the post check is only as good as the adapter's `posts`. What it says after a `forward` or an `add` is what's compared with, so an adapter that completes a half-made item has to check its text itself, and one that reads the posts before the reactions misses an edit in between.

## Deployment

Not applicable: no bundled adapter sends trust requests until 16.
