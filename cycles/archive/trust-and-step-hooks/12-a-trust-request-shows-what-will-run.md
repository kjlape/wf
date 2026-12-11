# 12: a trust request shows what will run

Status: done.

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

- **The date** is when the trust record was last written, in local time: its text doesn't always have one.
- **In full, too,** when the two versions have another file first, or the trusted bytes aren't exactly what wf writes for those files.
- **A run whose log can't be read** is passed over for the one before it, whose code is still trusted.
- **Each file's diff is a block of its own,** so its header can only be at a block's top. A file renamed is one removed and one added. Past 1,000 changed lines in a file, everything between its first and last change is shown as removed and then added.
- **In code every carriage return is named,** one at a line's end included: otherwise a change of line ends would show two lines that look the same. A file shown in full whose last line has no end says so, as a diff does (`\ No newline at end of file`).
- **`Visible`** now names a variation selector that styles no emoji, since a row of them after a letter is text nobody sees. Its new `line` is for names: one line, whatever is in it.
- **In a run's block** the further lines of a request or input start under its first, where no label can be. An added run's is as in the pitch: the workflow, request, inputs, then the branch.
- **The too-long page** keeps "Trusting it lets this code run ...", which is still true, and drops "To answer, react ...", which isn't.
- **The title** names the first run's workflow.
- The tests of `Waiting::Changes` are in `test/waiting_changes_test.rb`.

For 18, what a reader may still miss, none of it invisible: a long line runs off to the right of a code block; blanks that aren't spaces (no-break, braille) and letters that look like others read as what they look like; the literal text `<U+202E>` in a file reads as the character does. And with one `WF_STATE_DIR` set by hand for two projects, a request may be compared with the other's code.

## Deployment

Not applicable.
