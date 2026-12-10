# Cycle: structured questions

Status: done (5 slices; 01 to 04 done; 05 not done: the owner closed the cycle on 2026-12-10 without the real-run check, deciding to merge and release on 01 to 04 and the full suite, so structured questions are untested against a real agent; archived). Written 2026-12-07. `pitches/structured-questions.md` (one small cycle). Built on branch `structured-questions`, one worktree per slice, test-first, a commit per step.

## Goal

An agent that asks the owner something can offer the likely answers as options; the owner picks one with a keypress (TUI) or `wf reply --pick` (CLI), or answers outside them with a plain reply; and the agent's next message says unmistakably which kind of answer it got. Questions without options, and old runs' questions, look and replay exactly as today.

What is already there (cycle ask-the-owner, `cycles/archive/ask-the-owner/`):
- `wf ask` is `WritePath#ask` / `#record_question` (`lib/wf/write_path.rb:51`, `:61`): it joins its words (or stdin) into the question, checks the env contract, an owner, size, liveness and one open question, then appends agent-authored `question.asked{step, turn, text_ref}`. The CLI dispatches it at `lib/wf/cli.rb:72`.
- The projection folds it in `ask!` (`lib/wf/projection.rb:150`) into `State#question` `{seq, id, role, step, turn, text_ref, answer_ref, answer_seq, delivered}`; `answer!` (`:187`) takes a signed `question.answered{question, text_ref}`; `question.delivered` (`:322`) marks it delivered; `close_question!` (`:204`) moves it to `closed_question` on `step.entered` and `run.ended`.
- `wf reply [--run <id>] <text>` parses in `Reply#reply` (`lib/wf/reply.rb:32`) and records through `Actions::Reply.call(store:, run:, text:, key:)` (`lib/wf/actions/reply.rb:24`), which the TUI shares (`lib/wf/tui.rb:208`). Without `--run` it picks the one asked run, or lists `wf reply --run ...` lines (`actions/reply.rb:74`).
- The runner delivers in `Executors::Agent#deliver` (`lib/wf/executors/agent.rb:211`): `Render.answer(question:, answer:, step:, wf:)` (`lib/wf/render.rb:51`) typed into the tab, recorded as `question.delivered{question, prompt_ref}`.
- The turn prompt's ask guidance is `Render::ASK_LINE` (`lib/wf/render.rb:41`), repeated at the end of `Render.answer`.
- Reading side: `Views::Asked` and `Views.asked_of_owner` (`lib/wf/views/support.rb:41`, `:45`) feed the inbox's `asked` entries (`lib/wf/views/inbox.rb:24`, `:92`, reply line `:120`) and `wf reply` without `--run`; `Views.asked` (`support.rb:77`) is the `asked:` line of `wf status` (`cli.rb:701`); `Views::Run.question` / `question_rows` / `question_text` (`lib/wf/views/run.rb:89`, `:102`, `:109`) are the question row in `wf show` and the TUI's run view (`lib/wf/tui/frame.rb:214`) and its pager.
- The TUI's reply form is `App::Form` with `kind: :reply` and no exits (`lib/wf/tui/app.rb:308`, `:465`); the answer form's exit picker is `Frame.picker` (`lib/wf/tui/frame.rb:272`), laid out by `form_layout` (`:239`), tapped through `App::Choose`; `App::Submit` (`app.rb:504`) carries `run, exit, text, kind` to `Tui.submit`.
- Test doubles: the fake adapter's `ask` action (`lib/wf/adapters/fake.rb:201`) calls the write path through a lambda built in `test/support/acceptance.rb:117`; the fake owner's `on_question` entries play `{reply: {text:}}` through `Actions::Reply` (`test/support/acceptance.rb:223`).

## Decided (owner, 2026-12-07)

Every slice follows these; a slice that finds one wrong stops and asks.

1. **2 to 4 options per ask.** One option is refused, as the pitch says; so are more than 4.
2. **`wf reply --pick other ...` is refused.** The only way to answer outside the options is a plain `wf reply "<text>"`. `other` stays a reserved label (an ask with an option labelled `other` is refused).
3. **The TUI's reply form for a question with options opens with the first option preselected.**
4. **`--pick <label>` matches the full label exactly, case-insensitive; no prefix matching. `--pick <number>` is 1-based.**

And from the pitch: options exist only when passed with `--option` (never parsed out of the question text); single choice; one open question per run; agents only; owner steps, `wf answer` and exits are unchanged; options are not exits (the TUI picker is shared, nothing else).

## Decided after planning (owner, 2026-12-07, on the planner's recommendations)

The questions this plan left open. Each slice's "Decided before this slice starts" names the ones it uses.

5. **Storage.** `question.asked` carries the options inline as `options: [{label, description}]`. A plain ask records no new key, so old logs and AT-1 to AT-11 are unchanged.
6. **A pick** is recorded in `question.answered` as `pick: <label>`. A plain reply records nothing new; "other" means the question had options and no pick was recorded.
7. **Label rules** (on top of 1 and 2 and an empty label being refused): at most 40 characters; a digit-only label is refused; duplicates are compared ignoring case; a newline in a label or description is refused.
8. **Separator.** The views show an option as `label — description` (em dash).
9. **Refusals** use the existing exit codes: 66 for a malformed ask or an unknown pick, 67 for `--pick` on a question without options. Every message says what was wrong. A refused `--pick other` names `wf reply "<text>"` as the way to answer otherwise; an unknown pick lists the options.
10. **The reply hint** for a question with options, in the inbox and in `wf reply`'s list when several runs are waiting, is two lines:
    ```
    reply: wf reply --run r-x --pick <n> ["<note>"]
       or: wf reply --run r-x "<text>"
    ```
11. **`picked:`** shows on `wf show`'s question row (`asked: … delivered  picked: Tabs`), in the pager text ("The owner picked: Tabs" and the note), and on `wf status`'s `asked:` line (`…, delivered, picked: Tabs`).
12. **`wf reply`'s arguments:** `--run` and `--pick` in either order, before the note.
13. **A pick delivered:** a first line `picked: <label>`, then "The owner picked option N: <label> (<description>)." and "Their note: …" if there is one.
14. **An answer outside the options delivered:** a first line `picked: other`, then "The owner chose none of your options. Their answer: … Reconsider how you framed the question before you carry on; if you still need a decision, ask again with wf ask."
15. **The turn prompt:** one sentence added to the ask line: `Offer choices with --option "<label>: <why>" (2 to 4; your recommendation first, and say so); the owner can always answer outside them.`
16. **TUI inbox entries** show a count on the detail line ("(2 options)"), not the list.
17. **The TUI picker** is labelled `pick:  `; its keys are Tab and ←/→ only, no number keys.
18. **`picked:` after the step ends:** not shown; the run view shows only the current step's question, as today.

## Decided while building (owner, 2026-12-07)

19. **`--option` anywhere in `wf ask`'s arguments:** before, after or mixed in among the question's words, which are the other words in order (the pitch's own example puts the options after the question). `--` ends the flags: every word after it is question text, so a question can contain `--option`. Nothing else changes: the refusals and their order, a plain ask's event, and an `--option` with no value refused. This replaces 01's "options only before the question's words".

## How the cycle runs

- One builder agent per slice, each in its own worktree branched from `structured-questions` after its dependencies merged, test-first (red, green, refactor), a commit per step; merge back into `structured-questions` when `rake test` passes. Set the slice's `Status:` line when it is done.
- **The AT rule:** AT-1 to AT-11 pass unchanged. A question asked without `--option`, and its reply, write exactly the events they write today (no new payload key), so AT-8 is untouched and old logs replay and display as before (the pitch's last No Go). 02 adds AT-12.
- The projection stays a pure fold and the views stay pure (`lib/wf/views/`, `lib/wf/tui/app.rb`, `frame.rb`).
- Small choices go in the slice's own "Decisions (made while building)" section, not DECISIONS.md, so parallel branches don't collide there; the cycle's close-out copies them over. The event change goes in LEAKS as §23 (01 writes it, 02 adds the pick).
- README and USAGE (`lib/wf/cli.rb:25`, `:27`) are updated by the slice whose behavior they describe.

```sh
bin/cycle use structured-questions
bin/cycle            # the slices and their Status: lines
```

## Slices

| # | Slice | Delivers | Depends on | Size | Files touched |
|---|---|---|---|---|---|
| 01 | [the agent offers options](01-the-agent-offers-options.md) | `wf ask --option`, its refusals, options in `question.asked` and the projection, numbered options under the question in `wf inbox`, `wf show` | none | S ~120 | `lib/wf/write_path.rb`, `lib/wf/projection.rb`, `lib/wf/views/{support,inbox,run}.rb`, `test/support/acceptance.rb` (ask lambda), `lib/wf/cli.rb` (USAGE line), README, LEAKS |
| 02 | [the owner picks an option](02-the-owner-picks-an-option.md) | `wf reply --pick <n\|label> [note]` and its refusals, the pick in `question.answered` and the projection, `Actions::Reply`'s `pick:`, the agent told which option was picked, `picked:` in `wf show`/`wf status`/the run view, AT-12 | 01 | S ~130 | `lib/wf/reply.rb`, `lib/wf/actions/reply.rb`, `lib/wf/projection.rb` (`answer!`), `lib/wf/render.rb` (`answer`), `lib/wf/executors/agent.rb` (`deliver`), `lib/wf/views/{support,inbox,run}.rb`, `test/support/acceptance.rb` (fake owner), `acceptance/012-*`, `lib/wf/cli.rb` (USAGE), README, LEAKS |
| 03 | [the agent knows it was told otherwise](03-the-agent-knows-it-was-told-otherwise.md) | a plain reply to a question with options is delivered as "none of your options", with the owner's text and the instruction to reconsider; the turn prompt tells agents to offer options | 02 | S ~40 | `lib/wf/render.rb` (`answer`, `ASK_LINE`), README, `skill/wf-onboard/SKILL.md` (one sentence) |
| 04 | [the owner picks in the TUI](04-the-owner-picks-in-the-tui.md) | the reply form's option picker with **other** last, the first option preselected, "note (optional)" / "your answer", an empty **other** refused in the form, the pick submitted through `Actions::Reply` | 01; merges after 02 | S ~140 | `lib/wf/tui/app.rb`, `lib/wf/tui/frame.rb`, `lib/wf/tui.rb` (`submit`), README (TUI paragraph) |
| 05 | [a real question with options](05-a-real-question-with-options.md) (not done: skipped by the owner, 2026-12-10) | a real run's agent asks with options, the owner picks in the TUI (and once answers outside them), the agent acts on it, the run delivers | 02, 03, 04 | owner | this file only |

Sizes are non-test LOC, bottom-up × 1.5 (see Calibration).

### Order and what can run at once

```
01 ──> 02 ──> 03 ─┐
  └──> 04 ────────┴──> 05
```

| Wave | Slices, in parallel | Why they don't collide |
|---|---|---|
| 0 | 01 | everything else reads the options it records |
| 1 | 02, 04 | 02: `reply.rb`, `actions/reply.rb`, `projection.rb`, `render.rb`, `executors/agent.rb`, `views/*`, the AT harness; 04: `tui/app.rb`, `tui/frame.rb`, `tui.rb` only. 04 calls `Actions::Reply.call(..., pick:)`, the keyword 02 adds: 04 builds and tests against an injected `reply:` double (as `test/tui_reply_test.rb` does) and **merges after 02**, then runs `rake test` against the real one. Both touch README in different paragraphs (02 the `wf reply` paragraph, 04 the TUI paragraph): a trivial rebase |
| 2 | 03 (and 04 if still running) | 03: `render.rb` and docs only. 02 also changes `Render.answer`, so 03 waits for 02; 03 and 04 share only README |
| 3 | 05 | the owner's |

Without parallel worktrees the order is 01, 02, 03, 04, 05.

## Done check (pitch) → slices

| # | Check | Delivered by | Proven where |
|---|---|---|---|
| 1 | `wf ask` with `--option` flags records options; a bad set (one, more than 4, duplicate, empty label, `other`) is refused with nothing recorded; a plain `wf ask` is unchanged | 01 | `test/ask_test.rb`; AT-8 unchanged |
| 2 | the inbox and `wf show` list the options under the question, numbered | 01 | `test/asked_inbox_test.rb`, `test/question_show_test.rb` |
| 3 | `wf reply --pick <n\|label> [note]` answers with an option; `--pick` on a question without options, `--pick other`, an unknown label or number are refused; a plain `wf reply` still works | 02 | `test/reply_test.rb` |
| 4 | the agent's next message names the picked option and the note | 02 | `test/render_ask_test.rb`, AT-12 |
| 5 | the agent's next message after a plain reply to a question with options says none were chosen, gives the text, and tells it to reconsider | 03 | `test/render_ask_test.rb`, `test/ask_runner_test.rb` |
| 6 | the turn prompt tells agents to offer options, recommended first, and that the owner can answer outside them | 03 | `test/render_ask_test.rb` |
| 7 | `wf show` and the run view display `picked: <label>` (or other) next to the answer | 02 | `test/question_show_test.rb`, `test/tui_run_view_test.rb` |
| 8 | the TUI reply form shows the picker with **other** last, the first option preselected; with an option the field is an optional note, with **other** it is required and labelled "your answer"; an empty **other** is refused in the form | 04 | `test/tui_reply_test.rb`, `test/tui_form_frame_test.rb` |
| 9 | old runs' questions display and replay as today | 01, 02 | AT-1 to AT-11 unchanged; projection tests on a log without options |
| 10 | a real run asks with options and the owner picks from the TUI | 05 | the owner; not checked: the owner closed the cycle without it, 2026-12-10 |

## Prerequisites

| Prerequisite | Needed by | Delivered by | Status |
|---|---|---|---|
| Inline payload strings up to `Store::INLINE_CAP` (4 KiB per string field, `lib/wf/store.rb:21`, `:249`) | 01 (if options are inline) | none | present; a label or description over that is refused by the write path before `Store#append` would raise |
| Signatures cover the whole payload (canonical JSON of the envelope, `lib/wf/signatures.rb:12`–`:20`) | 02 (a pick is signed with the answer) | none | present: a new payload key is signed with no change to `Signatures` |

No new gems, tools or config keys.

## Calibration

Departure from `draft-slices`, as in the daemon cycle: there are no PRs to calibrate against (no GitHub remote; work lands by `bin/deliver` or by merging a cycle branch). `team norm: not established`; sizes are bottom-up × 1.5, S ≤ 100–150, M ≤ 200. Nearest analogues by commit, non-test `lib/`+`exe/` lines: ask-the-owner 01's `wf reply` (ab1a697, 144), ask-the-owner 02's `wf reply` without `--run` (5084c7c, 44); recent single-job commits on `lib/` run 2 to 51 lines (the last 12, 8b4ab79 … f7f0123). Recompute after 01 and 02 land and re-estimate 03 and 04 if they ran over.

## Risks

| Risk | Affects | Mitigation |
|---|---|---|
| A new key on a plain ask or reply would change AT-8's expected events and old logs' display | 01, 02 | the AT rule above: no new key unless options or a pick are given; a projection test folds an AT-8 log exactly as before |
| `wf ask`'s question is its joined words; adding flags means a question that contains `--option` changes meaning | 01 | decided 19: `--option` is a flag wherever it stands and `--` ends the flags, so a question that needs the literal text puts it after `--` |
| The TUI form's field and picker were built for exits (`App::Form#exit`, `#fields`, `field_key`); reusing them for options could make `other` look like an exit | 04 | the pitch's Rabbit Hole: options stay on the question; the form gets its option list from the inbox entry, and `Submit` carries a pick, never an exit |
| A long description list pushes the text field off a phone's screen | 04 | `form_layout` already cuts the question and points at Ctrl-O; option lines are cut the same way (decided in 04) |
| 02 and 04 are built at once against `Actions::Reply`'s new `pick:` keyword | 04 | the keyword is named here; 04 merges after 02 and re-runs `rake test` |

## Slice audit

- **Minimal:** every slice traces to a pitch section and a done check (table above). Left out as not asked: multi-select, several questions per ask, parsing options out of prose, options for owner steps or scripts (Rabbit Holes and No Gos); remembering answers (No Go); showing closed questions' picks after their step ends (the run view shows only the current question today, `views/run.rb:79`; unchanged).
- **Sufficient:** call sites. `WritePath#ask` is called from `CLI` (`cli.rb:72`) and the AT harness's ask lambda (`test/support/acceptance.rb:117`), both updated by 01. `Actions::Reply.call` is called from `Reply#reply` (`reply.rb:50`, 02), `Tui.submit` (`tui.rb:218`, 04) and the fake owner (`test/support/acceptance.rb`, 02). `Render.answer` is called only from `Executors::Agent#deliver` (`executors/agent.rb:212`; 02 passes the pick, 03 changes only `Render`). `Views::Asked` is built only in `asked_of_owner` (01). `Views::Run.question_rows` is used by `wf show` and the TUI frame (`frame.rb:214`): one change in 01 (options) and 02 (picked) reaches both.
- **No duplication:** the options are parsed and validated once (01, write path) and read everywhere from the projection; pick resolution lives once, in `Actions::Reply` (02), which the CLI and the TUI both call.
- **Right-sized:** every code slice ≤ ~140 LOC by estimate.
- **Floor:** 03 is small (~40) but kept apart from 02: the agent notices it (it is told to reconsider instead of carrying on), it is a different rule (an answer outside the options vs a pick), and it can ship after 02 or be dropped without losing the pick. The turn prompt's guidance goes with it so agents are not told to offer options before an answer outside them is delivered as such.

## Departures from the draft-slices procedure

- **Layout:** `cycles/structured-questions/` (now `cycles/archive/structured-questions/`), not `slices/structured-questions/`: this repository's cycles live under `cycles/` and `bin/cycle` reads that layout (as `cycles/archive/daemon/00-overview.md` recorded). Slice files follow the repository's format (Status line, Goal, Behavior, Tests, Done when) with the skill's Job, size, axis, dependencies and Deployment added.
- **Parallel waves:** listed with each slice's files so disjoint slices can run in separate worktrees.
- **No product review:** there is no `pitches/.reviews/structured-questions.md`. The pitch was shaped with the owner, who settled the four decisions above when asking for this plan. Recorded as an exception, not as a passing review or an approved bet.
- **Open questions:** the developer asked that open product and design questions go to the owner directly rather than into this plan with recommendations; the owner has since decided them all (5 to 18 above).
- **Owner slice:** 05 is a dogfood check, like `cycles/archive/ask-the-owner/03-a-real-question.md`; the skill would call it a ship checkpoint. It is a slice here because `bin/cycle pick` stops at a `Status:` that mentions the owner.
- **Calibration:** no PRs (above).
