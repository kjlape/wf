# 07: a GitHub reply comes back

Status: not started.

- **Depends on:** 06. **Parallel with:** 03, 05, 09, 10, 11, 12 (wave 2). **Lane:** C.
- **Size:** S, est ~105 LOC (bottom-up ~70 × 1.5: listing comments per issue ~25, reactions on option comments ~25, normalizing signals ~20; analogue: 06). **Axis:** operation (poll).
- **Files:** `adapters/github-issues/wf-hook-github` (`poll`), `test/fixtures/gh-stub` (only if a new route kind is needed), `test/adapter_github_test.rb`, `test/adapter_github_smoke_test.rb`.
- **Decided before this slice starts** (overview P1: the adapter reports every signal and filters nothing).

**Job:** When the owner 👍s an option's comment or comments on an issue, wf's next poll hears about it, observed via the adapter's `poll` result listing a `pick` or `comment` signal with author, time and URL.

## Goal

The GitHub half of pitch decision 10's inbound side. The rules that turn signals into an answer are 03's; this slice only reports.

## Behavior

- **`poll`** with `items: [{key, ref}]`: per item, `gh api repos/<o>/<r>/issues/<n>/comments --paginate`; the comments posted by the adapter's own account that start `N. ` are option comments (the account from `gh api user`, once per call); for each, `gh api .../issues/comments/<id>/reactions` and every `+1` becomes `{key, kind: "pick", option: N, author: <login>, at, url: <comment url>}`. Every other comment not by the adapter's account (and not wf's own close comment) becomes `{key, kind: "comment", text: body, author, at, url}`. Returns `{signals}` across all items.
- An issue that no longer exists or is inaccessible: `{error}` naming it (the whole hook fails; 02 records it).
- **Smoke (optional, manual):** extends 06's smoke test: after forwarding, it prints the issue URL and waits up to `WF_SMOKE_WAIT` seconds (default 0: skipped) for a human 👍, then checks `poll` reports it.

## Tests

`test/adapter_github_test.rb` with canned `gh api` JSON (recorded from real responses' shape): a 👍 on option 2 becomes a pick with option 2; a plain comment becomes a comment; the adapter's own comments are not signals; two items in one call; reactions other than `+1` ignored; a 404 returns `{error}`.

## Done when

Given canned comments with a 👍 by `octocat` on the second option comment and a comment by `octocat`, `poll` returns one `pick` (option 2) and one `comment`, both with author, time and URL, and `rake test` passes without network.

## Deployment

Not applicable beyond 06's.
