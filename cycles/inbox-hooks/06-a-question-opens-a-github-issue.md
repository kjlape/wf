# 06: a question opens a GitHub issue

Status: done (2026-12-10). `rake test`: 1282 runs, 0 failures (1269 before). The user-facing text is a draft for the owner's review; it and the other choices made while building are under "Decisions (made while building)" below.

- **Depends on:** 01 (the protocol spec, the helper, the fake request shapes). **Parallel with:** 02, 08 (wave 1), then everything in wave 2 but 07. **Lane:** C (GitHub).
- **Size:** S, est ~115 LOC (bottom-up ~75 × 1.5: `forward` ~55 with the repository mapping, the marker and option comments, `close` ~15, `main` ~5; analogue: none (greenfield adapter); `lib/wf/adapters/herdr.rb`'s CLI wrapping is the nearest pattern). **Axis:** operation (forward and close; poll is 07).
- **Files:** new `adapters/github-issues/wf-hook-github`, new `test/fixtures/gh-stub`, new `test/adapter_github_test.rb`, new `test/adapter_github_smoke_test.rb`, `Rakefile` (exclude `test/adapter_*_smoke_test.rb` from `test`; new `smoke:hooks`), README (its subsection).
- **Decided before this slice starts** (overview P2, P3, P9; owner answer O1: an optional `default_repo`, no silent fallback).

**Job:** When wf forwards a question to the GitHub hook, the owner sees one issue in the project's mapped repository with the question, its run and step, and one comment per option to 👍, observed via the stub `gh`'s recorded calls (and, opt-in, a real issue under `rake smoke:hooks`).

## Goal

Pitch decisions 9 and 10 for GitHub, outbound, and the close half of 12. Built against `adapters/PROTOCOL.md` alone; no core slice is needed to test it.

## Behavior

- **Settings:** `repos` (sub-table, project → `owner/repo`), optional `default_repo` (owner answer O1). No repository for the question's project: `{error: "no repo for <project>"}` (02b keeps it as `not forwarded`, not the hook failing; 11 shows it).
- **`forward`:** first searches the repository for an issue carrying the key's marker (`gh issue list --label wf --search "<marker>" --state all --json number,url,body`); found, returns it without creating anything (a lost state file is rebuilt, decision 7). Else `gh issue create --repo R --title <first line, cut at 80> --body <body> --label wf --label wf:<project>` (creating missing labels with `gh label create --force` once per repository), then one `gh issue comment` per option, `N. <label> — <description>` followed by the hidden marker `<!-- wf:option N -->`. Body: the question in full, `run <run> · <project> · <step> · <role>`, how to answer (with options: `👍 the option you pick. To add a note, comment first, then 👍 the option. To answer in your own words, comment and 👍 your own comment.`; without: `Comment to answer.`; final wording in this slice's Decisions), and the marker `<!-- wf:key <key> -->`. Returns `{ref: "<repo>#<number>", url}`. Every comment wf posts (options, and 05's closing comment) carries a `<!-- wf:… -->` marker, so `poll` (07) tells wf's comments from the owner's by the marker, never by author: the adapter's `gh` account may be the owner's own. No state is needed for them.
- **`close`:** `gh issue comment <ref> --body "<outcome.text> <!-- wf:closed -->"` then `gh issue close <ref>`; an issue already closed is fine.
- **The stub** `test/fixtures/gh-stub` (installed as `gh` in a temp dir first on PATH): appends its argv to `$GH_STUB_LOG` and answers from `$GH_STUB_ROUTES` (a JSON file mapping argv patterns to stdout and exit status).
- **Smoke (optional, manual):** `test/adapter_github_smoke_test.rb` runs only under `rake smoke:hooks` and skips unless `WF_SMOKE_GITHUB_REPO` names a throwaway repository and `gh auth status` succeeds: it forwards a question with two options, checks the issue, labels, marker and comments through `gh`, closes it.

## Tests

`test/adapter_github_test.rb`, running the adapter as a process with the stub: forward creates the issue with title, body, how-to-answer text, marker and both labels, and one comment per option, each with its `wf:option N` marker; a question without options posts no option comments; an existing marker returns that issue and creates nothing; an unmapped project returns the `no repo` error, `default_repo` is used when set; a failing `gh` returns `{error}` with its stderr; close comments then closes.

## Done when

The GitHub adapter, given a `forward` request for a question with two options in a mapped project, makes the stub record `issue create` with labels `wf` and `wf:acme/storefront`, two `issue comment` calls, and returns `{ref, url}`; `close` records a comment and `issue close`; `rake test` passes without network, and `rake smoke:hooks` is skipped without `WF_SMOKE_GITHUB_REPO`.

## Decisions (made while building)

- **Size:** the adapter is ~120 lines with comments (~90 of code), against ~115 estimated.
- **User-facing text, a draft for the owner's review:**
  - Title: the question's first non-empty line, stripped; over 80 characters, its first 79 then `…`.
  - Body, four paragraphs: the question in full; `run <run> · <project> · <step> · <role>`; with options `👍 the option you pick. To add a note, comment first, then 👍 the option. To answer in your own words, comment and 👍 your own comment.`, without `Comment to answer.`; `<!-- wf:key <key> -->`.
  - Option comment: `N. <label> — <description>` (`N. <label>` when the description is null or empty), a blank line, `<!-- wf:option N -->`.
  - Closing comment: `<outcome.text>`, a blank line, `<!-- wf:closed -->`.
  - Labels: `wf`, colour `5319e7`, description `A question from a wf agent`; `wf:<project>`, colour `d4c5f9`, description `wf questions from <project>`.
- **Labels:** `gh label list --repo R --search wf --json name --limit 1000`, then `gh label create ... --force` for each missing one only, so an owner's own colours and descriptions on existing labels are left alone. This costs one `label list` per forward (no state to remember a repository by).
- **The marker search** is `--search '"wf:key <key>" in:body'`; GitHub's search is loose, so the issue is the one whose body contains the exact `<!-- wf:key <key> -->`. GitHub's search index can lag a new issue by seconds, so a forward right after another of the same key could miss it; P4's lock and the state file make that unlikely, and the smoke test waits for the index before checking it.
- **Errors:** an unmapped project answers `{error: "no repo for <project>"}` with exit 0 and calls no `gh`; a failing `gh` is the helper's `{error: "gh: exit <n>: <stderr's last line>"}` with exit 1; a malformed ref is `not a GitHub issue ref: "<ref>" (want owner/repo#number)`, exit 1. Close relies on `gh issue close` exiting 0 for an issue already closed (it warns on stderr); a retried close posts a second closing comment (the protocol's "may skip" is not taken).
- **Partial forward (owner decision):** if an option comment fails after the issue is created, forward answers `{error}`; the next forward finds the issue by its marker, reads its comments (`gh api repos/R/issues/N/comments --paginate --slurp`), and posts only the option comments whose `<!-- wf:option N -->` is missing, never a second copy. A question without options reads no comments. `adapters/PROTOCOL.md` now says this for every adapter, in place of "a found item posts nothing"; Fizzy follows the same rule.
- **A marker counts only from wf's own account, as the last line** (review, 2026-12-10). Anyone can comment `<!-- wf:option 2 -->` on a public issue, unseen, or open an issue with a forged `wf:key`. So a key, option or closed marker is trusted only as the last non-blank line of something posted by the login `gh` runs as (`gh api user`, looked up at most once per call, and only when needed). That account may be the owner's own. A `gh` later logged in as somebody else no longer takes the old login's markers as wf's.
- **Over-long text is cut, ending in `…`** (review, 2026-12-10), so `forward` and `close` succeed and the marker stays the last line. GitHub refuses a body over 65,536 characters; `gh` gets it as one command-line argument, which Linux holds to 128 KiB, so text of many multi-byte characters is cut sooner. Only the question, option or outcome is cut, never the lines after it. A label over GitHub's 50 characters is `wf:<project>` cut to 44 with its `…`, then the first 6 hex digits of the project name's SHA-256, so two long names keep two labels; a label's description is cut at 100.
- **The stub's routes** are a JSON list of `{argv, stdout, stderr, exit}` matched by argv prefix, first wins; an unmatched call exits 99, so tests see any call they did not expect. Its log is one JSON argv array a line.
- **For 07:** the adapter is a `WfHookGithub` module with `module_function` verbs and a `gh` wrapper; `poll` is one more method and one more entry in the `WfHook.run` table. `parse_ref` already splits a ref into repo and number.

## Deployment

The adapter ships in the gem (01's `adapters/**/*`) and is found after PATH (P7). Rollback: remove the hook from `config.toml`; issues already opened stay until closed by hand.
