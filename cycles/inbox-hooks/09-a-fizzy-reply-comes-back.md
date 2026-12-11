# 09: a Fizzy reply comes back

Status: done.

- **Depends on:** 08. **Parallel with:** 03, 05, 07, 10, 11, 12 (wave 2). **Lane:** D.
- **Size:** S, est ~100 LOC (bottom-up ~65 × 1.5; analogue: 07). **Axis:** operation (poll).
- **Files:** `adapters/fizzy/wf-hook-fizzy` (`poll`), `test/fixtures/fizzy-stub` (if needed), `test/adapter_fizzy_test.rb`, `test/adapter_fizzy_smoke_test.rb`.
- **Decided before this slice starts** (overview P1).

**Job:** When the owner comments on a card or 👍s a comment there, wf's next poll hears about it, observed via the adapter's `poll` result listing `comment` and `thumbs_up` signals.

## Goal

Decision 14's inbound side under decision 10's rule (the 👍 is the send button), with Fizzy's comment reactions. As 07, it reports every comment and 👍 and decides nothing.

## Behavior

- **`poll`** with `items`: per card, `fizzy comment list` (JSON); each comment becomes a `comment` signal with `option` N when it carries 08's `wf:option N` marker, else null (one with `wf:closed` is not reported); `fizzy reaction list` on each comment, and a 👍 reaction becomes `{kind: "thumbs_up", comment_id, by, at}`. Comments are told apart by marker, never by author. Fizzy reaction content is free text: the adapter takes `👍` (and `+1`) as a thumbs-up; anything else is not a signal. If a reaction carries no time, `at` is when this poll saw it, and Decisions records that (overview Prerequisites).
- A missing card: `{error}`.
- **Smoke (optional, manual):** as 07's, with `WF_SMOKE_WAIT`.

## Tests

`test/adapter_fizzy_test.rb` with canned JSON: an option comment is reported with its `option`; a 👍 on it is a `thumbs_up` with reactor and time; an owner's comment is a comment with `option: null`, whoever's account posted it; the closing comment is not reported; a `🎉` reaction is ignored; a missing card returns `{error}`.

## Done when

Given canned comments with a 👍 by the whitelisted user on option 1, `poll` returns the option comments and one `thumbs_up` on option 1's comment with reactor and time, and `rake test` passes without network.

## Deployment

Not applicable beyond 08's.

## Decisions (made while building)

- **Size:** the adapter grew from 121 to 172 lines (poll ~30, forward's repair ~15, the wording ~5); on the estimate. The stub needed nothing new: a route's args are a prefix, so `comment list --card 42` and `reaction list --card 42 --comment o1` answer per card and per comment.
- **The signal shape is GitHub's**, field for field: a `comment` has `key`, `kind`, `id` (Fizzy's comment id, a string), `author` (`creator.email_address`), `text` (`body.plain_text`, the marker line included, as GitHub's `text` keeps its hidden marker), `at` (`created_at`), `url` (the comment's own `url`) and `option`; a `thumbs_up` has `key`, `kind`, `comment_id`, `by` (`reacter.email_address`) and `at`. A comment carrying `wf:closed` is not reported and its reactions are not read.
- **An untrusted marker** (08's Decisions) makes an ordinary comment, `option: null`, as GitHub's.
- **What counts as a 👍** (owner): the reaction's content, trimmed, is 👍 alone or with one skin-tone modifier (U+1F3FB to U+1F3FF), then optionally one U+FE0F variation selector (the same glyph; owner, after the merge), or `+1` or `:+1:`. Anything else, such as `👍👍` or `👍 nice`, is no signal.
- **A 👍's time is the time a poll first sees it** (owner). Fizzy's reaction JSON has `id`, `content`, `reacter` and `url`, and no time (checked in Fizzy's `_reaction.json.jbuilder`). The adapter is stateless, so its `at` is the poll's own time (one per poll, UTC, to the second) and moves on every poll. PROTOCOL.md allows a stand-in `at` but has no way to say so, so each such `thumbs_up` carries a new field, **`"at_is_poll_time": true`**: `at` is when this poll ran, not when the 👍 was given. A signal without it (GitHub's) has the service's time. wf (slice 03) keeps, in its own state, the first `at` it saw for each (`key`, `comment_id`, `by`) whose signal says `at_is_poll_time`, and orders by that. PROTOCOL.md is not changed in this slice; the field is to be added there under `thumbs_up`.
- **Fizzy lists no reaction counts with comments**, so poll makes one `reaction list` call per comment (GitHub's adapter skips comments with no `+1`). An inbox card has a handful of comments; fine.
- **A card that cannot be read** (any failing `fizzy` on it, or output that is not JSON) is in the result's `errors`, `{"<key>": "<ref>: <what fizzy said>"}`, and the other cards are reported, as GitHub's poll does (review, 2026-12-10). `poll` looks up the login before any card, so no `fizzy`, no login and no network still fail the call.
- **A deleted card is gone** (owner, 2026-12-10). Fizzy answers 404 (the CLI exits 2) for a deleted card and for one the login can't see alike. When reading or closing a card fails, the adapter asks for the card itself (`fizzy card show`): a 404 there while `fizzy board list` with the same login still lists the configured board is `gone`; anything else is the error it was. The board is read at most once per call. A card moved to a board the login can't see looks the same as a deleted one, and is dropped too.
- **08's wording, amended** (owner): the card, the option comments and the closing comment now say exactly what GitHub's do: the title is the first non-empty line, cut at 80 with `…`; the body is the question, `run <run> · <project> · <step> · <role>`, then `👍 the option you pick. To add a note, comment first, then 👍 the option. To answer in your own words, comment and 👍 your own comment.` (with options) or `Comment to answer.` (without); an option is `N. <label> — <description>`, an empty description dropped; closing posts `outcome.text`. Each is one HTML paragraph; only the markers differ from GitHub, as visible code lines. "Asked by wf:", "To answer:" and "Nothing is sent until the 👍" are gone.
- **`forward` repairs option comments** (owner): finding the card by its key, it lists the card's comments and posts each `wf:option N` comment that is missing, in order, never a second copy. A new card skips that list. The column is not re-applied to a found card.
- **Smoke:** after the second forward it deletes option 2's comment and forwards again (the comment is back, once), then polls and checks the option comments' signals; `WF_SMOKE_WAIT=<seconds>` waits for a person's 👍 and checks `by`, `at_is_poll_time` and an `at` within a minute of now.
