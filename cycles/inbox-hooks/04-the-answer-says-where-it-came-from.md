# 04: the answer says where it came from

Status: done (2026-12-10). `rake test`: 1241 runs, 0 failures, 0 errors under a UTF-8 locale; under `LC_CTYPE=C` 1 error that is not this slice's (`TuiInputTest#test_printable_characters_come_out_as_themselves`, invalid byte sequence in US-ASCII: the same on `inbox-hooks` before this slice, fixed on master by the TUI input UTF-8 commit, which `inbox-hooks` does not have yet). Choices made while building are under "Decisions (made while building)" below.

- **Depends on:** none. **Parallel with:** 01, then 02, 06, 08 (waves 0–1). **Lane:** B (event).
- **Size:** S, est ~60 LOC (bottom-up ~40 × 1.5: `Actions::Reply` ~15, the fold ~5, views ~20; analogue: structured-questions 02's `pick` on the same event). **Axis:** data variant (an answer given through a hook).
- **Files:** `lib/wf/actions/reply.rb` (`call`, `reply`: `via:`), `lib/wf/projection.rb` (`answer!`, `answer_rejection`), `lib/wf/views/support.rb` (`asked`), `lib/wf/views/run.rb` (`Question`, `question`, `question_rows`, `question_text`), `LEAKS.md` (§25). Tests: new `test/reply_via_test.rb`, `test/question_projection_test.rb`, `test/question_show_test.rb`, `test/tui_run_view_test.rb`.

**Job:** When an answer was given through a hook, the owner reading the run's history can see which hook and which remote person gave it, observed via `wf show <run>` printing `via github (octocat)` and the TUI's run view showing the same.

## Goal

Pitch decision 16. The owner key signs for someone else when a hook records an answer, so the log says who actually answered and where. This is independent of every hook slice: it is tested by calling `Actions::Reply` directly.

## Behavior

- **`Actions::Reply.call(..., via: nil)`**: `via` is `{hook, author, url}` (strings; `url` may be nil). With `via`, the payload is `{question, text_ref[, pick], via: {hook, author, url}}`, signed as the rest of the answer. Without it, the payload is exactly today's (the AT rule). A `via` missing `hook` or `author`, or with a field over `Store::INLINE_CAP`, is refused (exit 66, nothing recorded). The CLI's `wf reply` and the TUI pass no `via` and are unchanged (`lib/wf/reply.rb:55`, `lib/wf/tui.rb:220`, `test/support/acceptance.rb:130`).
- **The fold:** `answer!` keeps `via` on the question (`nil` without); `answer_rejection` makes a malformed `via` (not a hash, or no `hook`/`author`) an anomaly. `closed_question` keeps it.
- **Views:** `Views::Run::Question` gains `via` (`"github (octocat)"`); `question_rows` appends `  via github (octocat)` after `picked:` (or after the answer state without a pick); the pager adds `Answered via github by octocat: <url>`; `wf status`'s `asked:` line appends `, via github (octocat)`. `wf events` shows it raw, as it shows every payload.
- **The agent is told nothing new:** `Render.answer` is unchanged (pitch No Go: how the agent receives an answer doesn't change).
- **LEAKS §25:** "`question.answered` carries an optional `via` (cycle inbox-hooks 04)": what (`{hook, author, url}`, signed by the owner key on the remote author's behalf after the hook's whitelist), why the brief did not cover it (no answer came from anywhere but the owner's own terminal), cost later (low; readers of old logs see no key; principals, Next #2, will want to replace "owner signs for a whitelisted remote" with the remote principal's own signature).

## Tests

- `test/reply_via_test.rb`: `Actions::Reply.call(..., via:)` records the key, signed and verified; without `via` the payload equals today's; a malformed `via` is refused with nothing recorded.
- `test/question_projection_test.rb`: the fold keeps `via`; an unsigned or malformed `via` answer is an anomaly; a log without `via` folds as before.
- `test/question_show_test.rb`, `test/tui_run_view_test.rb`: `via github (octocat)` on the row, in the pager and on the `asked:` line; absent without `via`.

## Done when

An answer recorded with `via: {hook: "github", author: "octocat", url: "https://example.test/1"}` shows `via github (octocat)` in `wf show` and the TUI's run view, the event verifies against the owner key, AT-1 to AT-12 pass unchanged, LEAKS has §25, and `rake test` passes.

## Deployment

Not applicable: an additive, optional event field. Old logs replay unchanged; an older wf reading a newer log ignores the key.

## Decisions (made while building)

- **The payload's `via`** is always the three keys, `{"hook", "author", "url"}`, `url` null when the caller gave none; any other key the caller passes is dropped. `Actions::Reply.call(via:)` takes a hash with symbol or string keys, so slice 03 can pass `{hook:, author:, url:}`.
- **Refusals** (66, each ending `wf: nothing was recorded.`): `wf: the answer's via needs a hook and an author.` (not a hash, or `hook`/`author` missing, not a string, or blank); `wf: the answer's via url is not a string.`; `wf: the answer's via author is N bytes; the limit is 4096.` (any field over `Store::INLINE_CAP`). They come last, after today's refusals and the pick.
- **The fold** keeps `via` as `{hook:, author:, url:}` (symbol keys, as `options`); the question carries `via: nil` from the ask on, as it does `pick`. A malformed `via` (not a hash, `hook` or `author` not a non-empty string, `url` neither null nor a string) is the anomaly `via <inspect> is not a hook and an author; ignored`, checked after the pick.
- **`Views::Run::Question#via`** is the fold's hash, not the string `"github (octocat)"` the slice named, because the pager also needs the URL; `Views.via(via)` renders `github (octocat)` for the row and the `asked:` line.
- **The pager's line** comes last, after the answer or the note: `Answered via github by octocat: <url>`, or `Answered via github by octocat` without a URL.
