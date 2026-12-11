# 16: a trust request on GitHub

Status: not started.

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

None yet.

## Deployment

Not applicable: needs `sends = [..., "trust"]`.
