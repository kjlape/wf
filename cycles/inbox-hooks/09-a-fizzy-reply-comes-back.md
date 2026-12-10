# 09: a Fizzy reply comes back

Status: not started.

- **Depends on:** 08. **Parallel with:** 03, 05, 07, 10, 11, 12 (wave 2). **Lane:** D.
- **Size:** S, est ~100 LOC (bottom-up ~65 × 1.5; analogue: 07). **Axis:** operation (poll).
- **Files:** `adapters/fizzy/wf-hook-fizzy` (`poll`), `test/fixtures/fizzy-stub` (if needed), `test/adapter_fizzy_test.rb`, `test/adapter_fizzy_smoke_test.rb`.
- **Decided before this slice starts** (overview P1).

**Job:** When the owner 👍s an option's comment or comments on a card, wf's next poll hears about it, observed via the adapter's `poll` result listing a `pick` or `comment` signal.

## Goal

Decision 13's inbound side under decision 10's rule, with Fizzy's comment reactions.

## Behavior

- **`poll`** with `items`: per card, `fizzy comment list` (JSON); the adapter's own comments (the account from `fizzy auth status` or `fizzy config`, once per call) that start `N. ` are option comments; `fizzy reaction list` on each, and a 👍 reaction becomes a `pick` signal for option N; other comments not by the adapter become `comment` signals. Fizzy reaction content is free text: the adapter takes `👍` (and `+1`) as the pick; anything else is not a signal.
- A missing card: `{error}`.
- **Smoke (optional, manual):** as 07's, with `WF_SMOKE_WAIT`.

## Tests

`test/adapter_fizzy_test.rb` with canned JSON: a 👍 on option 1 is a pick; a comment is a comment; the adapter's own comments are not signals; a `🎉` reaction is ignored; a missing card returns `{error}`.

## Done when

Given canned comments with a 👍 by the whitelisted user on option 1, `poll` returns one `pick` signal with option 1, author, time and URL, and `rake test` passes without network.

## Deployment

Not applicable beyond 08's.
