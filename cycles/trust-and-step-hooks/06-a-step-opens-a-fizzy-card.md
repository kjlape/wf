# 06: a step opens a Fizzy card

Status: not started.

- **Depends on:** 02. **Parallel with:** 04 and 05, 08. **Lane:** E (Fizzy).
- **Size:** S, est ~110 LOC. **Axis:** data variant.
- **Files:** `adapters/fizzy/wf-hook-fizzy`, `test/fixtures/fizzy-stub`, `test/adapter_fizzy_test.rb`, `test/adapter_fizzy_smoke_test.rb`, README (`### Fizzy`).

**Job:** When a run waits at an owner step, the owner sees it as a Fizzy card with one comment per exit and all of its text, observed via the stub `fizzy`'s recorded calls (and `rake smoke:hooks` on the real service).

## Behavior

- The adapter says `protocols: [1, 2]`. A version 1 request does exactly what it does now.
- **`forward` at 2** (adapters/PROTOCOL.md, "Version 2"): the item's `title` and `body`, then `wf:part N` comments, then one comment per choice. On the hook's board and column, as a question. Each post fits one command-line argument.
- `literal` blocks: a preformatted block, escaped, with every line and space kept, so nothing in it is markup, a mention or a link.
- It finds and completes a partly made item by its markers, as version 1 does. A choice comment is never posted before every part is.
- **`poll` at 2:** the same comments and 👍s; `wf:part N` comments are left out, as `wf:closed` is. `close` needs nothing.
- `react`, `add`, `thumbs_down` and `posts` are 17's. Until then a `forward` with `react` is refused: `{"error": "this adapter doesn't send trust requests yet"}`, so nothing half-sent is possible.

## Tests first

In `test/adapter_fizzy_test.rb`:
- `test_a_step_opens_a_card_with_a_comment_per_exit`
- `test_a_long_step_continues_in_comments_before_its_exits`
- `test_a_step_of_more_than_ten_posts_is_too_long_and_posts_nothing`
- `test_a_forward_cut_short_posts_only_the_missing_parts_and_exits`
- `test_a_literal_keeps_its_lines_and_spaces_and_its_html_is_escaped`
- `test_a_steps_part_comments_are_not_reported`
- `test_a_trust_request_is_refused_until_this_adapter_can_show_one`
- `test_a_question_is_forwarded_as_before`

The smoke test gains one step with a literal of awkward text: blank lines, HTML and a mention. Whether Fizzy's editor and CLI keep a `<pre>` with blank lines is an **assumption**; the CLI stops passing HTML through at a blank line (`wf-hook-fizzy`, `paragraph`), so blank lines need writing some other way. Settle it here; trust requests on Fizzy depend on it.

## Done when

The stub shows the item, its parts and its exits in order; a version 1 question makes the same calls as before this slice; `rake test` passes.

## Decisions (made while building)

None yet.

## Deployment

Not applicable: used only by a hook that sends steps.
