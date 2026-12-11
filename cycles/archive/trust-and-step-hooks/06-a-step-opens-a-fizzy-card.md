# 06: a step opens a Fizzy card

Status: done.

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

**Fizzy shows code exactly.** Settled on real Fizzy (2026-12-11), and kept by the smoke test. A `<pre>` whose line ends are `<br>` comes back as it was sent: blank lines, leading and trailing spaces, tabs, a 3,000-character line, a post of 125 KB. Escaped HTML stays text. Fizzy links addresses in a paragraph but not in a `<pre>`, and makes no mention in either. Its stylesheet shows a `<pre>` unwrapped, a long line scrolling sideways, and its scripts recolor only a `<pre>` that names a language, which ours doesn't. So 17 needn't stop.

- A `<pre>` with real line ends does break, after a paragraph: at the first blank line the CLI reads the rest as Markdown. Hence `<br>`. (`&#10;` survives too, but HTML drops a `<pre>`'s first line end, and a piece of a literal may begin with one.)
- A literal always ends with a `<br>`, which shows as no line of its own. Without it Fizzy's plain text puts the marker after it on the literal's last line, where it isn't found.
- A carriage return is a line end. A NUL, which no argument can hold, is shown as `␀`. Other control characters reach Fizzy unseen: making them visible is wf's (PROTOCOL.md).
- A `text` isn't cut by `paragraph`, which a version 1 question's is: cutting would hide from `WfHook.posts` that it doesn't fit.
- `question` and `step` each say what a card is to hold, and `put` finds or makes it. A question's calls and their order are unchanged.
- **A card found by its key must say what's being sent**, as on GitHub (05): `card 41 is already there for this, but says something else`. Fizzy's plain text is compared with the HTML's, but for spaces and line ends, which it makes its own.
- **`posts` for a step** (after the security review, 04), as on GitHub (05): the card's and comments' HTML, as 17 has it, which this adapter has from there. Two more calls a poll for each step. An edit put back before wf looks doesn't show.
- Version 1's `poll` still reports a comment that says `wf:part N`.

For 17: a comment's `updated_at` changes on an edit **and on a reaction**, so it can't tell that a post was edited. A card has only `last_active_at`.

## Deployment

Not applicable: used only by a hook that sends steps.
