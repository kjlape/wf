# 08: a question opens a Fizzy card

Status: done; its wording, and forward repairing missing option comments, amended by 09 (see 09's Decisions).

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

## Decisions (made while building)

- **Size:** the adapter is 121 lines with comments (about 90 of code), the stub 32; on the estimate.
- **Markers are visible**, each in its own `<p><code>…</code></p>` line: `wf:key <key>` on the card, `wf:option N` and `wf:closed` on comments. Fizzy's API docs say rich text is sanitized, which in Rails drops HTML comments, and a hidden marker would be missing from the card's plain `description` too, which is what the key lookup reads. `rake smoke:hooks` checks the markers survive in plain text.
- **Rich text is sent as HTML**, escaped, on one line: the CLI passes markdown or HTML through goldmark, which keeps a raw HTML block only up to a blank line, so a question's own `*` or `1.` is never read as markdown. Lines of the question become `<br>`.
- **A marker counts only from wf's own account, as the last line** (review, 2026-12-10), as GitHub's (06's Decisions): the card's or comment's `creator.id` must be one of the users `fizzy identity show` lists for the login (one per Fizzy account), and the marker the last non-blank line of its plain text. A card's creator stays wf's when somebody else with access to the board edits its description; that edit is trusted.
- **Over-long text is cut, ending in `…`** (review, 2026-12-10), as GitHub's (06's Decisions). Fizzy's API docs state no limit, and its schema keeps rich text as a `longtext`; the limit is the one command-line argument the CLI gets it in, 128 KiB of escaped HTML.
- **A failing `fizzy`'s reason** is the `error` of the JSON it prints on stdout (its stderr is empty): `fizzy: exit 2: Resource not found: <url>`. The 404 itself is told by exit status 2.
- **The key lookup** is `fizzy card list --board B --indexed-by all --all` and a match on the description whose last line is the key's marker. No `--search`: how Fizzy's search tokenizes `:`, `@` and `/` is unknown. This lists the whole board on every forward; fine for an inbox board, slow for a busy one. The smoke test checks a closed card is still found (that `all` includes closed cards).
- **Board and column** are matched by exact id or exact name, before anything is created. `no board in [hooks.fizzy]: set board = "<name or id>"`, `no board "<name>" on fizzy` and `no column "<name>" on board "<board>"` are `{error}` with exit 0 (this question cannot be forwarded as configured); a failing `fizzy` is the helper's `{error}` with exit 1 and the CLI's reason (below).
- **`ref`** is the card number as a string; `url` is the card's `url`.
- **The title** is the question's first line, cut at 80 with `…`, as 06.
- **`close`** reads the comments first and skips a second `wf:closed` comment on a retry, then always runs `fizzy card close`. Whether closing a closed card is an error in Fizzy is unchecked by docs; the smoke test closes twice.
- **The Rakefile** gains `smoke:hooks` (all `test/adapter_*_smoke_test.rb`) and their exclusion from `rake test`, as 06 also does: whichever merges second takes one copy.
- **For 09:** Fizzy's documented reaction JSON has `id`, `content`, `reacter` (with `email_address`) and `url`, and **no `created_at`**; comments have `created_at`. So the 👍's `at` needs a stand-in (PROTOCOL.md allows the poll's time, documented), unless the smoke test finds an undocumented timestamp. Reactions are free text up to 16 characters, so 09 should decide which contents count as 👍 (`👍`, `👍🏻`…, `+1`?). Comments are read with `fizzy comment list --card N --all --quiet`; the option marker is in `body.plain_text`.

## Deployment

As 06: shipped in the gem, found after PATH; rollback by removing the hook.
