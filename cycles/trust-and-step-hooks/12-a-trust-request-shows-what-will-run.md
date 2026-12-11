# 12: a trust request shows what will run

Status: not started.

- **Depends on:** 08 (its request's shape only). **Parallel with:** 09, 10, 11. **Lane:** G (request).
- **Size:** M, est ~165 LOC (bottom-up ~110 × 1.5: the page ~60, what changed ~25, making text visible ~25). **Axis:** business rule.
- **Files:** new `lib/wf/waiting/page.rb`, new `lib/wf/waiting/changes.rb`, new `lib/wf/visible.rb`. Tests: new `test/waiting_page_test.rb`, new `test/visible_test.rb`.

**Job:** When wf asks the owner to trust a workflow, what they read is exactly what would run, observed via the page's blocks in `test/waiting_page_test.rb`.

## Behavior

**`Waiting::Page`**, pure: a request, its runs, its bundle and what it's compared with, to version 2's `{title, body, react}`. Title `Trust and run fix? (acme/storefront)`. Body, in the approved words:

```
Trust this workflow and start a run?

This run was refused because its workflow isn't trusted yet:

  project    acme/storefront (branch main)
  workflow   fix
  request    add a copy-to-clipboard button
  input      pr = 42

What changed since the version you trusted on 2026-12-03:

  <the diff>

Trusting it lets this code run on your machine, as you, in any
project, from now on. Scripts and other files it uses are not shown.

To answer, react to the comment below headed "React here".
Nothing else here counts.
```

- Several runs: `Trust this workflow and start 2 runs?`, `These 2 runs were refused because their workflow isn't trusted yet:` and a block each. An agent's: `asked by   dev, in run r-77c0`. No branch outside git. Nothing to compare with: `The workflow, in full:` and each file under its name.
- The react comment: `React here`, then `👍 trust this workflow and start every run waiting on it`, `👎 decline`.
- An added run: `Also waiting:`, its block, `A 👍 above now starts this run too, and a 👎 declines it.`; on a request that was too long, `It starts once the workflow is trusted in wf.` instead.
- Too long: the body without the code, ending `It's too long to show here, so it can't be approved here. Review it in wf, then run: wf trust <digest>. The run then starts by itself.`, and no react comment.
- **Everything not wf's own words is `literal`**: code, request, inputs, project, branch, workflow and role names.

**`Waiting::Changes`:** the code of the project's latest run whose digest is still trusted (its `workflow.bound` digest is a blob in the project's store), as a unified diff per file, helpers added and removed included. The date is the trust record's. The very same code as that run's, no such run, or a blob that's gone: in full.

**`Wf::Visible`:** text in which nothing can hide or reorder. Control characters but newline and tab, Unicode's format characters (bidirectional controls, zero-width, soft hyphen, tags), invalid bytes and line separators become `<U+202E>`; a lone carriage return too, since it can overprint. Blank-looking trailing space in code stays. What's shown differs from the file only where it says so.

## Tests first

- `test/visible_test.rb`: `test_bidirectional_and_zero_width_characters_are_named`, `test_a_carriage_return_is_named`, `test_invalid_bytes_are_named`, `test_ordinary_text_accents_and_emoji_are_untouched`, `test_tabs_and_newlines_stay`.
- `test/waiting_page_test.rb`: `test_the_first_request_shows_every_file_in_full`, `test_the_next_shows_what_changed_since_the_version_last_trusted`, `test_a_helper_added_or_removed_shows`, `test_a_last_run_whose_code_is_not_trusted_is_not_compared_with`, `test_a_blob_that_is_gone_means_in_full`, `test_several_runs`, `test_a_run_an_agent_asked_for`, `test_every_word_not_wfs_is_literal`, `test_a_request_that_imitates_wfs_wording_stays_literal`, `test_the_too_long_page_has_no_react_comment`, `test_an_added_run`.

## Done when

For each case the blocks read as approved; applying a page's diff to the version it was compared with gives the bundle's bytes (a test); `rake test` passes.

## Decisions (made while building)

None yet.

## Deployment

Not applicable.
