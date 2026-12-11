# 05: a step opens a GitHub issue

Status: done (the smoke test on the real service is the owner's to run).

- **Depends on:** 02. **Parallel with:** 04 and 06, 08. **Lane:** D (GitHub).
- **Size:** S, est ~110 LOC. **Axis:** data variant.
- **Files:** `adapters/github-issues/wf-hook-github`, `test/fixtures/gh-stub`, `test/adapter_github_test.rb`, `test/adapter_github_smoke_test.rb`, README (`### GitHub Issues`).

**Job:** When a run waits at an owner step, the owner sees it as a GitHub issue with one comment per exit and all of its text, observed via the stub `gh`'s recorded calls (and `rake smoke:hooks` on the real service).

## Behavior

- The adapter says `protocols: [1, 2]`. A version 1 request does exactly what it does now.
- **`forward` at 2** (adapters/PROTOCOL.md, "Version 2"): the item's `title` and `body`, then `wf:part N` comments, then one comment per choice. Labels as for a question. The `wf` label's description stays. Each post fits GitHub's 65,536 characters and one command-line argument.
- `literal` blocks: a fenced code block whose fence is longer than any run of backticks in it, so nothing in it can end the block, mention anyone, link, or be an HTML comment. `text` blocks are Markdown, as questions are.
- It finds and completes a partly made item by its markers, as version 1 does. A choice comment is never posted before every part is.
- **`poll` at 2:** the same comments and 👍s; `wf:part N` comments are left out, as `wf:closed` is. `close` needs nothing.
- `react`, `add`, `thumbs_down` and `posts` are 16's. Until then a `forward` with `react` is refused: `{"error": "this adapter doesn't send trust requests yet"}`, so nothing half-sent is possible.

## Tests first

In `test/adapter_github_test.rb`:
- `test_a_step_opens_an_issue_with_a_comment_per_exit`
- `test_a_long_step_continues_in_comments_before_its_exits`
- `test_a_step_of_more_than_ten_posts_is_too_long_and_posts_nothing`
- `test_a_forward_cut_short_posts_only_the_missing_parts_and_exits`
- `test_a_literal_cannot_end_its_own_code_block_mention_anyone_or_hide`
- `test_a_steps_part_comments_are_not_reported`
- `test_a_trust_request_is_refused_until_this_adapter_can_show_one`
- `test_a_question_is_forwarded_as_before`

The smoke test gains one step with a literal of awkward text.

## Done when

The stub shows the item, its parts and its exits in order; a version 1 question makes the same calls as before this slice; `rake test` passes.

## Decisions (made while building)

- **HTML in a `text` is shown as written**, not acted on (`<b>` reads `<b>`; links such as `<https://example.com>` still work): an open `<!--`, `<pre>` or `<template>` would hide everything after it, the code blocks included. In inline code that has a tag the escape shows (`&lt;b>`). A question's text is untouched.
- **A code block in a `text` is made a block of its own** before the split, so it's code in every part it's cut into, and one left open ends with its text. A block in a list is taken out of the list.
- **An exit whose label doesn't fit a comment** is `too_long` too: nothing at version 2 may be cut.
- Parts are left out of a `poll` at version 2 only; at 1 nothing changes.
- The "10 posts" are the item and its parts; exits aren't counted.
- **An issue found by its key must say what's being sent** (its body, and each part and exit it has), or it gets nothing and the step is not forwarded: `example/inbox#12 is already there for this, but says something else`. It may be the short form of a step sent in full now. Compared with `WfHook.fingerprint`. A question's is completed as before.
- No change in `wf_hook.rb` or the stub `gh`.
- **`posts` for a step** (after the security review, 04): `forward` reads the issue, its parts and its exits back (`option N` in `posts`) and refuses one that doesn't read as it was sent; a poll of an item with `"posts": true` says what they read now, after its 👍s. One GraphQL call each, 16's, which this adapter has from there with the rest of 16.

## Deployment

Not applicable: used only by a hook that sends steps.
