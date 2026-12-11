# 17: a trust request on Fizzy (the first thing cut)

Status: not started.

- **Depends on:** 06. **Parallel with:** 14, 15, but built after 16. **Lane:** E (Fizzy). **Merges into:** `remote-owner-trust`.
- **Size:** M, est ~150 LOC (bottom-up ~100 × 1.5). **Axis:** data variant.
- **Files:** `adapters/fizzy/wf-hook-fizzy`, `test/fixtures/fizzy-stub`, `test/adapter_fizzy_test.rb`, `test/adapter_fizzy_smoke_test.rb`, README (`### Fizzy`).

**Cutting it** costs nothing else: 06 already refuses trust requests (`not forwarded: this adapter doesn't send trust requests yet`). Nothing depends on this slice but 18's scope.

**Job:** When a trust request goes out, the owner reads it on a Fizzy card and reacts to one comment, observed via the stub `fizzy`'s calls and `rake smoke:hooks`.

## Behavior

- As 16, on Fizzy: the react comment last, marked `wf:react` in a visible code line; `add`; 👎 reactions (👎 in any skin tone, `-1`, `:-1:`) as `thumbs_down` at the poll's time, as 👍s are; `posts` from the card's and comments' plain text.
- **Fizzy may change what it stores** (its rich text reformats), so `posts` are read back after posting and only ever compared with another reading.
- **The gap, stated in the README:** Fizzy isn't known to say when a comment was edited, so an edit put back before wf looks isn't noticed. If 06 found that Fizzy can't show a literal faithfully, **stop and tell the owner**: a trust request that isn't shown exactly can't go there.
- A 👍 and a 👎 first seen in one poll have the same time. Then neither counts, until one is taken back; it isn't wf's to guess which came first.

## Tests first

`test/adapter_fizzy_test.rb`: `test_a_trust_request_is_posted_whole_with_the_react_comment_last`, `test_a_repair_posts_no_react_comment_while_a_part_is_missing`, `test_an_added_run_is_one_comment`, `test_both_thumbs_in_every_form_are_reported`, `test_an_edited_card_or_comment_changes_its_fingerprint`, `test_a_reformatted_post_has_a_steady_fingerprint`, `test_a_deleted_part_is_missing_from_posts`. `test/hooks_reactions_test.rb`: `test_both_first_seen_in_one_poll_count_for_neither`.

## Done when

The tests above and the smoke test on a throwaway board pass; `rake test` passes.

## Decisions (made while building)

None yet.

## Deployment

Not applicable.
