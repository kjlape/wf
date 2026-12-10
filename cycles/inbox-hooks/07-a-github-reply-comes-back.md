# 07: a GitHub reply comes back

Status: not started.

- **Depends on:** 06. **Parallel with:** 03, 05, 09, 10, 11, 12 (wave 2). **Lane:** C.
- **Size:** S, est ~105 LOC (bottom-up ~70 × 1.5: listing comments per issue ~25, reactions on every comment ~25, normalizing signals ~20; analogue: 06). **Axis:** operation (poll).
- **Files:** `adapters/github-issues/wf-hook-github` (`poll`), `test/fixtures/gh-stub` (only if a new route kind is needed), `test/adapter_github_test.rb`, `test/adapter_github_smoke_test.rb`.
- **Decided before this slice starts** (overview P1: the adapter reports every signal and filters nothing).

**Job:** When the owner comments on an issue or 👍s a comment there, wf's next poll hears about it, observed via the adapter's `poll` result listing `comment` and `thumbs_up` signals with author, time and URL.

## Goal

The GitHub half of pitch decision 10's inbound side. The rules that turn signals into an answer (the 👍 as the send button) are 03's; this slice only reports, and reports everything: a note is a comment before a 👍, so the adapter can't know which comments matter.

## Behavior

- **`poll`** with `items: [{key, ref}]`: per item, `gh api repos/<o>/<r>/issues/<n>/comments --paginate`. Each comment becomes `{key, kind: "comment", id, author: <login>, text: body, at: created_at, url, option}`, `option` N when it carries `<!-- wf:option N -->` (06), else null; a comment with `<!-- wf:closed -->` is not reported. For every comment, `gh api .../issues/comments/<id>/reactions` (skipped when the comment's `reactions.total_count` is 0) and every `+1` becomes `{key, kind: "thumbs_up", comment_id: id, by: <login>, at: created_at}`. Comments are told apart by marker, never by author: the owner may be the adapter's own `gh` account. Returns `{signals}` across all items.
- An issue that no longer exists or is inaccessible: `{error}` naming it (the whole hook fails; 02 records it).
- **Smoke (optional, manual):** extends 06's smoke test: after forwarding, it prints the issue URL and waits up to `WF_SMOKE_WAIT` seconds (default 0: skipped) for a human 👍, then checks `poll` reports it.

## Tests

`test/adapter_github_test.rb` with canned `gh api` JSON (recorded from real responses' shape): an option comment is reported with its `option`; a 👍 on it is a `thumbs_up` with the reactor and time; an owner's comment by the same account as the option comments is still reported as a comment with `option: null`; a 👍 on that comment is reported; the closing comment is not reported; two items in one call; reactions other than `+1` ignored; a 404 returns `{error}`.

## Done when

Given canned comments where `octocat` commented and then 👍'd the second option comment, `poll` returns both option comments (`option` 1 and 2), `octocat`'s comment (`option: null`) and one `thumbs_up` on option 2's comment, each with author, time and URL, and `rake test` passes without network.

## Deployment

Not applicable beyond 06's.
