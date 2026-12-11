# 16: a trust request on GitHub

Status: done.

- **Depends on:** 05. **Parallel with:** 13, 14, 15. **Lane:** D (GitHub). **Merges into:** `remote-owner-trust`.
- **Size:** M, est ~170 LOC (bottom-up ~113 × 1.5). **Axis:** data variant. Past 135, split `poll` (reactions and posts) off.
- **Files:** `adapters/github-issues/wf-hook-github`, `test/fixtures/gh-stub`, `test/adapter_github_test.rb`, `test/adapter_github_smoke_test.rb`, README (`### GitHub Issues`).

**Job:** When a trust request goes out, the owner reads it on GitHub and reacts to one comment, observed via the stub `gh`'s calls and `rake smoke:hooks`.

## Behavior

- **Public repositories:** an item of kind `trust`, and each `add`, is refused when the repository is public and the hook's settings don't have `public_trust = "yes"`: `example/inbox is public; trust requests go there only with public_trust = "yes"`. Asked of GitHub each time, so a repository made public later is caught; one whose visibility can't be read is refused too. Any other value of the setting is an error naming it. Steps and questions aren't asked.
- **`forward`:** 05's, then the react comment **last of all**, marked `<!-- wf:react -->`. When repairing a partly made issue it's posted only once every part is there.
- **`add`:** a comment marked `<!-- wf:added w-2 -->`, posted once.
- **`poll`:** for an item with `react`: that comment with `"react": true`, its 👍s, and its 👎s (`-1`) as `thumbs_down`, with their times; and `posts`, what the issue (title and body) and each of wf's own comments on it says now, by 02's `fingerprint`. Comments count by their marker and the adapter's account, as now.
- **Edits put back:** GitHub can say when an issue or comment was last edited (GraphQL `lastEditedAt`); it goes in the fingerprint. **Assumption:** that field, and that a reaction, a label or closing doesn't change it; settle it in the smoke test. If it doesn't hold, the text alone, and say so in the pitch's and README's gap.
- The added calls are only for trust items: an issue read and one comments list each.

## Tests first

`test/adapter_github_test.rb`: `test_a_trust_request_is_posted_whole_with_the_react_comment_last`, `test_a_repair_posts_no_react_comment_while_a_part_is_missing`, `test_a_public_repository_is_refused_without_the_setting`, `test_a_public_repository_with_public_trust_is_sent_to`, `test_visibility_that_cannot_be_read_is_refused`, `test_a_step_goes_to_a_public_repository`, `test_an_added_run_is_one_comment`, `test_reactions_on_the_react_comment_are_reported_with_their_times`, `test_an_edited_body_title_part_or_added_comment_changes_its_fingerprint`, `test_a_deleted_part_is_missing_from_posts`, `test_somebody_elses_react_marker_is_nothing`, `test_an_issue_that_cannot_be_read_is_an_error_not_fewer_posts`.

## Done when

The stub shows the request in order and reports reactions and edits; the smoke test passes against a throwaway **private** repository; `rake test` passes.

## Decisions (made while building)

- **The assumption holds**, tried on the real service: `lastEditedAt` is null until the text is edited, is set by an edit and stays set when it's put back. A reaction given or taken back, a label, another comment, closing and reopening leave it alone. Editing a **title** doesn't set it, so the number of the issue's `RenamedTitleEvent`s is in the fingerprint too.
- **Each post's id is in its fingerprint**, and so is a copy of one by the adapter's own account: a post deleted and posted again, or posted twice, isn't the one that was sent.
- **A minimized (hidden) comment is left out of `posts`**, as a deleted one is. GitHub records no edit for it, so one shown again before wf looks doesn't show.
- **`forward` reads it all back**, and answers `example/inbox#12 doesn't read as it was sent` unless every post is there once, with the words sent and never edited. Otherwise what somebody changed meanwhile would be what wf compares with. For the same reason an issue that has the react comment but lacks a part gets nothing (`... says something else`): a 👍 there may have been given without it.
- **`add` says only its own posts**, not the issue's others, which may have been edited since `forward`. A long one's parts are marked `wf:added w-2 part 2`, and called `added w-2 part 2` in `posts`.
- **`poll` reads the posts after the 👍s**, so a change made before one is never missed. Of two comments marked `wf:react` by the adapter's account only the first is `react`, and the fingerprint covers both.
- **The short form of a request too long** holds its runs' requests, so it's held back from a public repository too.
- **`internal` repositories aren't public.** With `public_trust = "yes"` GitHub isn't asked.
- **The setting's error:** `public_trust: unknown "no" (known: "yes")`.

## Deployment

Not applicable: needs `sends = [..., "trust"]`.
