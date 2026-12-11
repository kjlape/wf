# 07: a GitHub reply comes back

Status: done (2026-12-10). `rake test`: 1288 runs, 0 failures (1282 before). The choices made while building are under "Decisions (made while building)" below; the 👍 smoke check has not been run against the real GitHub.

- **Depends on:** 06. **Parallel with:** 03, 05, 09, 10, 11, 12 (wave 2). **Lane:** C.
- **Size:** S, est ~105 LOC (bottom-up ~70 × 1.5: listing comments per issue ~25, reactions on every comment ~25, normalizing signals ~20; analogue: 06). **Axis:** operation (poll).
- **Files:** `adapters/github-issues/wf-hook-github` (`poll`), `test/fixtures/gh-stub` (only if a new route kind is needed), `test/adapter_github_test.rb`, `test/adapter_github_smoke_test.rb`.
- **Decided before this slice starts** (overview P1: the adapter reports every signal and filters nothing).

**Job:** When the owner comments on an issue or 👍s a comment there, wf's next poll hears about it, observed via the adapter's `poll` result listing `comment` and `thumbs_up` signals with author, time and URL.

## Goal

The GitHub half of pitch decision 10's inbound side. The rules that turn signals into an answer (the 👍 as the send button) are 03's; this slice only reports, and reports everything: a note is a comment before a 👍, so the adapter can't know which comments matter.

## Behavior

- **`poll`** with `items: [{key, ref}]`: per item, `gh api repos/<o>/<r>/issues/<n>/comments --paginate`. Each comment becomes `{key, kind: "comment", id, author: <login>, text: body, at: created_at, url, option}`, `option` N when it carries `<!-- wf:option N -->` (06), else null; a comment with `<!-- wf:closed -->` is not reported. For every comment, `gh api .../issues/comments/<id>/reactions` (skipped when the comment's `reactions.total_count` is 0) and every `+1` becomes `{key, kind: "thumbs_up", comment_id: id, by: <login>, at: created_at}`. Comments are told apart by marker, never by author: the owner may be the adapter's own `gh` account. Returns `{signals}` across all items.
- An issue that no longer exists or is inaccessible: `{error}` naming it (the whole hook fails; 02 records it). *Since the review of 2026-12-10, an entry in `errors`; see Decisions.*
- **Smoke (optional, manual):** extends 06's smoke test: after forwarding, it prints the issue URL and waits up to `WF_SMOKE_WAIT` seconds (default 0: skipped) for a human 👍, then checks `poll` reports it.

## Tests

`test/adapter_github_test.rb` with canned `gh api` JSON (recorded from real responses' shape): an option comment is reported with its `option`; a 👍 on it is a `thumbs_up` with the reactor and time; an owner's comment by the same account as the option comments is still reported as a comment with `option: null`; a 👍 on that comment is reported; the closing comment is not reported; two items in one call; reactions other than `+1` ignored; a 404 returns `{error}`.

## Done when

Given canned comments where `octocat` commented and then 👍'd the second option comment, `poll` returns both option comments (`option` 1 and 2), `octocat`'s comment (`option: null`) and one `thumbs_up` on option 2's comment, each with author, time and URL, and `rake test` passes without network.

## Decisions (made while building)

- **Size:** `poll` is ~45 lines with comments, against ~105 estimated; no stub change was needed (its argv-prefix routes match `gh api <path>`).
- **An untrusted marker** (06's Decisions) makes an ordinary comment: reported, `option: null`, its 👍s too, a forged `<!-- wf:closed -->` included. `poll` looks the login up first, so not being logged in fails the call before any item is read.
- **Paging:** `gh api <path> --paginate --slurp`, which prints one array per page, flattened; one call per issue for comments and one per comment for reactions. `--slurp` needs gh 2.48 or later (the owner's is 2.106.1).
- **Reactions are fetched only for comments whose `reactions["+1"]` count is not 0**, tighter than the slice's `total_count`, so a comment with only a heart costs no call. A comment without a `reactions` rollup is asked anyway. The `+1` filter still applies to what comes back.
- **The closing comment** (`<!-- wf:closed -->`) is dropped before its reactions are asked for, so a 👍 on it is not reported either (the protocol's 👍s are on reported comments only).
- **Errors:** an item that cannot be read (any `gh` failure on it, a 404 included, output that is not JSON, or a malformed ref) is in the result's `errors`, `{"<key>": "<ref>: gh: exit <n>: <stderr's last line>"}`, with none of its signals, and the other items are reported (review, 2026-12-10; before, the whole poll failed). `poll` looks up the login before any item, so no `gh`, no login and no network still fail the call.
- **Signals come in GitHub's order:** per item, each comment followed by its 👍s. The protocol allows any order; wf orders by `at`.
- **Smoke:** after the second forward it polls the real issue and checks the two option comments come back (numeric string id, `#issuecomment-<id>` URL, author, ISO 8601 time), so the real comment shape is checked without a person. `WF_SMOKE_WAIT=<seconds>` adds the wait for a human 👍 on an option.

## Deployment

Not applicable beyond 06's.
