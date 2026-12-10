# 09: a Fizzy reply comes back

Status: not started.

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
