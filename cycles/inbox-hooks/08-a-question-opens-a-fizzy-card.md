# 08: a question opens a Fizzy card

Status: not started.

- **Depends on:** 01. **Parallel with:** 02, 06 (wave 1), then everything in wave 2 but 09. **Lane:** D (Fizzy).
- **Size:** S, est ~100 LOC (bottom-up ~65 × 1.5: `forward` ~45 with board and column lookup, marker and option comments, `close` ~10, `main` ~5; analogue: 06). **Axis:** operation (forward and close; poll is 09).
- **Files:** new `adapters/fizzy/wf-hook-fizzy`, new `test/fixtures/fizzy-stub`, new `test/adapter_fizzy_test.rb`, new `test/adapter_fizzy_smoke_test.rb`, `Rakefile` (adds the file to `smoke:hooks`; 06 creates the task), README (its subsection).
- **Decided before this slice starts** (overview P2, P3, P9).

**Job:** When wf forwards a question to the Fizzy hook, the owner sees one card on the configured board (in the configured column, if any) with the question and one comment per option to 👍, observed via the stub `fizzy`'s recorded calls (and, opt-in, a real card under `rake smoke:hooks`).

## Goal

Pitch decision 14, outbound, and the close half of 12, with the same 👍 rule as GitHub (decision 10). A second adapter on a different service is what proves the protocol isn't GitHub-shaped.

## Behavior

- **Settings:** `board` (name or id, required), optional `column` (name or id). Neither found: `{error}` naming it.
- **`forward`:** first `fizzy search` (or `card list --board`) for a card whose description carries the marker `wf:key <key>`; found, returns it. Else `fizzy card create --board B --title <first line> --description <body>` with the run, project, step, role, how to answer (the same wording as 06: the 👍 is the send button) and the marker; `fizzy card column` into the column if set; one `fizzy comment create` per option, `N. <label> — <description>` with the marker `wf:option N` (hidden if Fizzy's rich text keeps an HTML comment, else a short visible suffix; settled by the smoke test and recorded in Decisions). Returns `{ref: <card number or id>, url}`. All calls with `--json` (or `--quiet`) and parsed.
- **`close`:** `fizzy comment create` with `outcome.text` and the marker `wf:closed`, then `fizzy card close`. As on GitHub, wf's comments are told from the owner's by marker, never by author.
- **The stub** mirrors 06's (`$FIZZY_STUB_LOG`, `$FIZZY_STUB_ROUTES`).
- **Smoke (optional, manual):** skips unless `WF_SMOKE_FIZZY_BOARD` names a throwaway board and `fizzy auth status` succeeds.

## Tests

`test/adapter_fizzy_test.rb` with the stub: forward creates the card on the board, moves it to the column when set, posts one comment per option with its marker, returns `{ref, url}`; an existing marker returns that card; an unknown board returns `{error}`; close comments then closes.

## Done when

The Fizzy adapter, given a `forward` request with two options and a `column`, makes the stub record `card create`, `card column` and two `comment create` calls, `close` records a comment and `card close`, and `rake test` passes without network.

## Deployment

As 06: shipped in the gem, found after PATH; rollback by removing the hook.
