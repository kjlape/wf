# 04: a step goes out, and its answer comes back

Status: done (built 2026-12-11; `rake test` passes under C.UTF-8 and C). New strings wait for the owner's eye: see Decisions.

- **Depends on:** 01, 02, 03. **Parallel with:** 05, 06, 08. **Lane:** A.
- **Size:** M, est ~150 LOC (bottom-up ~100 × 1.5). **Axis:** data variant (a second kind).
- **Files:** new `lib/wf/hooks/kinds/step.rb`, `lib/wf/hooks/kinds.rb` (one line), `lib/wf/hooks/pass.rb` (only the `sends` check, if 01 has no place for it), `lib/wf/views/support.rb` (`Waiting` gains the turn's id), README (`### Forwarding steps`). Tests: new `test/hooks_step_test.rb`.

**Job:** When a run stops at an owner step and the owner is away, the fake adapter gets one item for it, and a 👍 on an exit carries the run on, observed via `wf show` reading the exit and `via fake (octocat)`.

## Behavior

- **Which:** every `Views.waiting_on_owner` entry bound to the owner's key, in every project, for a hook whose `sends` has `steps`. **Key** `<run>:<seq>@<project>`, `seq` that of the visit's `turn.started`. Protocol 2, kind `step`.
- **Title:** the question's first line. **Body:** the question, then as approved:

  ```
  The run's request:
    <request>

  The latest report (verify, done):
    <text>

  run r-3f2a · acme/storefront · gated · approve

  👍 the answer you pick, below. To add a note, comment first,
  then 👍 the answer. A comment without a 👍 does nothing.
  ```

  The question, the request and the report are `literal` (the question was `text` at first: see Decisions). "The latest report" is the last step completed before this one (`projection.completed`), with its exit; a run with none has no such section. **Choices:** the step's exits, in order, the label alone (`1. approve`).
- **Too long** (`{"too_long": true}`): forwarded again at once as the question's title, the body `This is too long to show here, so it can't be answered here. Answer it in wf: wf answer --run <run> <exits>`, and no choices. It's still closed when the step ends.
- **Answers:** `Answers.decide` over the exits, then: a 👍 on one's own comment answers nothing and is noted. With no choices, nothing answers. Recording is `Actions::Answer` with the exit, the note as its text, `via`, and `turn`. A run that isn't live holds it (pitch decision 13 of inbox hooks).
- **Closing**, in `Outcome`'s words unchanged: `Answered via github (octocat): picked approve.`, `Answered via fizzy: picked approve.`, `Answered in wf.`, `Closed: the run ended (interrupted) before an answer.`
- **Turned off:** a hook whose `sends` loses `steps` sends no more, but its open items are still polled and closed.

## Tests first

`test/hooks_step_test.rb` (as `test/hooks_poll_test.rb`):
- `test_an_owner_step_goes_out_only_where_the_hook_sends_steps`
- `test_the_item_says_the_question_the_request_the_latest_report_and_the_exits`
- `test_a_first_step_has_no_latest_report`
- `test_a_thumbs_up_on_an_exit_answers_the_step_signed_with_via`
- `test_earlier_comments_are_the_answers_text_and_later_ones_are_not`
- `test_a_thumbs_up_on_ones_own_comment_answers_nothing_and_is_noted`
- `test_a_bare_comment_answers_nothing`
- `test_the_next_visit_to_the_step_is_a_new_item_and_the_old_ones_thumbs_up_is_late`
- `test_a_paused_runs_answer_is_held_and_recorded_once_live`
- `test_each_way_a_step_ends_closes_the_item_in_the_approved_words`
- `test_a_step_too_long_goes_out_without_exits`
- `test_an_adapter_of_version_1_still_gets_questions`
- `test_a_run_detached_to_the_daemon_keeps_its_item`

## Done when

A fake-agent run at an owner step goes on after a scripted 👍 on `approve`, the same step's second visit gets its own item, and `rake test` passes.

## Strings to show the owner before this merges

The note for a 👍 on one's own comment: `a step is answered by a 👍 on one of its exits`.

## Decisions (made while building)

- **`Wf::Visible` is built here** (`lib/wf/visible.rb`, `test/visible_test.rb`), as slice 12 specifies it: protocol 2 says wf has made invisible characters visible, and the adapters rely on it. Everything in a step's item goes through it, the question included. An invalid byte reads `<0xC3>`, having no code point. A zero-width joiner is named, so a joined emoji shows in its parts.
- **`pass.rb` has one small fix:** a forward answered `too_long` even in its short form is not forwarded (`too long to show`), rather than kept as an item with no ref.
- **An item's key is its visit's event,** so the id in the key is the `turn` `Actions::Answer` checks. `Views.waiting_on_owner` gives it as `turn`.
- **A paused run whose runner still holds its lock** counts as not live, so its answer is held.
- **An answer wf can't write just now** (the store failing) is tried again by the next pass, not noted.
- **The too-long text names the run as `<run>@<project>`,** which works from any directory.
- **A report or request with no text** shows as `(no text)`.
- **Strings beyond the approved ones, for the owner:** the note `a step is answered by a 👍 on one of its exits`; questions' notes in a step's words (`the step was already answered`, `the step already ended`, `held answer dropped: the step was answered via github`, `... in wf`); `too long to show`; `(no text)`.
- **What a step shows (`shows:`) is shown in full** (the owner's decision, 2026-12-11), not wf's opening of a long result and the path of its file. An owner step's `turn.started` with `shows:` now records `shows` (the reports' ids) and `opening_ref` (what the prompt says before them), since the prompt has only the openings. wf's own displays keep the prompt, so `wf show`'s event tail, which lists an event's fields, lists these two as well.
- **Each result is its heading (`### review (done)`), then a `literal`,** as the request and the report are, rather than `text`. The approved layout is unchanged, as it says nothing of `shows:`; but in full, as Markdown, a result would have had far more room to pass for the rest of the item.
- **The question is posted as it's written** (the owner's decision, 2026-12-11): a `literal`, as the request and the results are, never Markdown or HTML, so that nothing in it can hide or imitate wf's own lines. An agent's question stays as it was. With `shows:`, wf's lines after the question (`## Earlier steps (chosen for this step)`, and where the run started) are `text`. A prompt from an older wf, its results in it, is one `literal`. A blank question reads `(no text)`.
- **Long lines are left as they are** (the owner's decision, 2026-12-11): one runs off the right edge of its block, and the README says to scroll sideways.
- **What wf can't read in full sends the short form:** a result, report, request or question whose blob is missing or not what was written (its digest), a shown report the log lacks, and a prompt from an older wf that cuts a result. Its words are those for too long. If the question is what can't be read, its title is the step's name. A blob wf can't read just now (too many open files, say) posts nothing: the step is `not forwarded`, with the reason, and the next pass tries again.
- **The latest report and the request were already in full.** A script's output over 256 KB is cut when it's captured, and says so in its first line; nothing has the rest.

Made after a security review, before the release (2026-12-11):

- **A 👍 on a step is checked as one on a trust request is** (the owner's decision): a collaborator off the whitelist could reword wf's `1. approve` comment and keep its marker. As a 👍 is read, every post of wf's on the item must read as the adapter said it did after posting it (`posts`, PROTOCOL.md). One edited, deleted or hidden: no answer, the note `a post was changed or deleted`, and the item closes and another goes out for the same visit. Agents' questions stay as they were, at version 1.
- **The fresh item's key** is the visit's with a count after its seq, `r-1:9.2@acme/storefront`: the closed item keeps `r-1:9@...`, which a `forward` would find. The event's id is the key's without the count.
- **At most 3 fresh items a visit.** The fourth edited one closes with `... Nothing was answered. Answer it in wf.`, and the step is `not forwarded: its posts were changed 4 times; answer it in wf`. Those last words too when the hook no longer sends steps.
- **A held answer** goes by the same check on each poll while it's held, so it's dropped once a post changes. On an item that was deleted it's recorded as before: it was checked while the item could be read.
- **What can't be told isn't an edit:** a poll without the item's `posts` answers nothing, drops nothing and is tried again.
- **An item sent before `posts` were kept** is forwarded again under its own key: the adapter finds it, checks that it reads as sent and reports its posts. Until then nothing on it counts.
- **An adapter that reports no posts** has its steps `not forwarded: the adapter doesn't say what its posts read`. No version with steps is out, so version 2 can require them.
- **A name matches the whitelist ignoring the case of ASCII letters alone** (`Hooks.fold`): Ruby's other foldings make U+212A a `k`, another person's address.
- **The daemon reads the config before every pass** (the owner's decision), so nobody taken off a whitelist is let in until a restart. A hook taken out ends its thread; a thread of its own looks every 30 seconds for hooks added. Back-off stays as it was: a failing hook sees a change at its next try. With a config that can't be read there's no pass, and the log says so once (and `the config is read again`). `wf hooks` and `wf daemon status` already refuse such a config, so nothing is written to the hooks' states. A file that can't be opened, isn't UTF-8 or has a bad escape is such an error too.
- **The owner key** is read once, but looked for again until there is one.

## Deployment

Not applicable: nothing goes out until a hook's `sends` has `steps`.
