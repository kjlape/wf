# 06: a question opens a GitHub issue

Status: not started.

- **Depends on:** 01 (the protocol spec, the helper, the fake request shapes). **Parallel with:** 02, 08 (wave 1), then everything in wave 2 but 07. **Lane:** C (GitHub).
- **Size:** S, est ~115 LOC (bottom-up ~75 × 1.5: `forward` ~55 with the repository mapping, the marker and option comments, `close` ~15, `main` ~5; analogue: none (greenfield adapter); `lib/wf/adapters/herdr.rb`'s CLI wrapping is the nearest pattern). **Axis:** operation (forward and close; poll is 07).
- **Files:** new `adapters/github-issues/wf-hook-github`, new `test/fixtures/gh-stub`, new `test/adapter_github_test.rb`, new `test/adapter_github_smoke_test.rb`, `Rakefile` (exclude `test/adapter_*_smoke_test.rb` from `test`; new `smoke:hooks`), README (its subsection).
- **Decided before this slice starts** (overview P2, P3, P9; open item O1's default: an optional `default_repo`, no silent fallback).

**Job:** When wf forwards a question to the GitHub hook, the owner sees one issue in the project's mapped repository with the question, its run and step, and one comment per option to 👍, observed via the stub `gh`'s recorded calls (and, opt-in, a real issue under `rake smoke:hooks`).

## Goal

Pitch decisions 9 and 10 for GitHub, outbound, and the close half of 12. Built against `adapters/PROTOCOL.md` alone; no core slice is needed to test it.

## Behavior

- **Settings:** `repos` (sub-table, project → `owner/repo`), optional `default_repo` (O1). No repository for the question's project: `{error: "no repo for <project>"}` (02 records it; 11 shows it).
- **`forward`:** first searches the repository for an issue carrying the key's marker (`gh issue list --label wf --search "<marker>" --state all --json number,url,body`); found, returns it without creating anything (a lost state file is rebuilt, decision 7). Else `gh issue create --repo R --title <first line, cut at 80> --body <body> --label wf --label wf:<project>` (creating missing labels with `gh label create --force` once per repository), then one `gh issue comment` per option, `N. <label> — <description>`. Body: the question in full, `run <run> · <project> · <step> · <role>`, how to answer (the pitch's text: 👍 an option's comment, or comment to answer in your own words), and the marker `<!-- wf:key <key> -->`. Returns `{ref: "<repo>#<number>", url}`. Option comment ids are found again in `poll` (07) by their text and author, so they need no state.
- **`close`:** `gh issue comment <ref> --body <outcome.text>` then `gh issue close <ref>`; an issue already closed is fine.
- **The stub** `test/fixtures/gh-stub` (installed as `gh` in a temp dir first on PATH): appends its argv to `$GH_STUB_LOG` and answers from `$GH_STUB_ROUTES` (a JSON file mapping argv patterns to stdout and exit status).
- **Smoke (optional, manual):** `test/adapter_github_smoke_test.rb` runs only under `rake smoke:hooks` and skips unless `WF_SMOKE_GITHUB_REPO` names a throwaway repository and `gh auth status` succeeds: it forwards a question with two options, checks the issue, labels, marker and comments through `gh`, closes it.

## Tests

`test/adapter_github_test.rb`, running the adapter as a process with the stub: forward creates the issue with title, body, marker and both labels, and one comment per option; a question without options posts no option comments; an existing marker returns that issue and creates nothing; an unmapped project returns the `no repo` error, `default_repo` is used when set; a failing `gh` returns `{error}` with its stderr; close comments then closes.

## Done when

The GitHub adapter, given a `forward` request for a question with two options in a mapped project, makes the stub record `issue create` with labels `wf` and `wf:acme/storefront`, two `issue comment` calls, and returns `{ref, url}`; `close` records a comment and `issue close`; `rake test` passes without network, and `rake smoke:hooks` is skipped without `WF_SMOKE_GITHUB_REPO`.

## Deployment

The adapter ships in the gem (01's `adapters/**/*`) and is found after PATH (P7). Rollback: remove the hook from `config.toml`; issues already opened stay until closed by hand.
