# 17: a trust request on Fizzy (the first thing cut)

Status: done.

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

- **`posts` are of the HTML**, not the plain text: Fizzy keeps inline styles, and text under `display:none` is gone from the page and still in the plain text. Comparing that would let an edit hide code.
- **A card's fingerprint** also has its id, title, whether it has a picture, its to-do list (Fizzy shows both as part of the card), and the System user's comments that say its title was changed: so a title put back still shows. If Fizzy words those another way, the title alone is compared.
- **Moving, closing, postponing, tagging or reacting to a card is no edit.** Nothing wf said changes, and Fizzy postpones a card by itself. One moved to a board the login can't see is taken for deleted, as any card is.
- **`forward` reads it all back**, and answers `card 41 doesn't read as it was sent` unless every post is there once with the HTML sent. Fizzy's own ways are allowed for: its wrapper, quotes unescaped, no-break spaces escaped. Should it take to another, trust requests there stop going out, rather than go unchecked. As on GitHub, a card that has the react comment but lacks a part gets nothing, `add` says only its own posts, and `poll` reads them after the reactions.
- **`test_both_first_seen_in_one_poll_count_for_neither` is 14's**: the rule and `test/hooks_reactions_test.rb` are wf's, not the adapter's, and 14 is building them. Until it's there, a 👍 and a 👎 of one poll have the same `at`.
- **The stub `fizzy`** takes `"times"` on a route, so a card can read differently after it's been posted to.

For 18: any board member can edit a card's description, and a comment's style may be such (`margin-top:-500px` is kept) that it could cover what's above it; not tried on the page. Nothing checks for a published board.

## Deployment

Not applicable.
