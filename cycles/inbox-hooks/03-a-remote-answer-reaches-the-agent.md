# 03: a remote answer reaches the agent

Status: done (2026-12-10). `rake test`: 1354 runs, 0 failures. Choices made while building are under "Decisions (made while building)" below.

- **Depends on:** 02, 04. **Parallel with:** 05, 07, 09, 10, 11, 12 (wave 2). **Lane:** A.
- **Size:** M, est ~195 LOC (bottom-up ~130 × 1.5: the poll phase ~20, the 👍 rules ~65, recording ~20, holding and releasing a pending answer ~10, ignored notes ~15; analogue: structured-questions 02, `wf reply --pick`). **Axis:** workflow step (the inbound half). At the breakpoint: if bottom-up passes 135 once written, split the pending hold (owner answer O4) into its own slice after 05.
- **Files:** new `lib/wf/hooks/answers.rb`, `lib/wf/hooks/pass.rb` (poll phase), `lib/wf/hooks/state.rb` (`ignored`, `pending`), `adapters/PROTOCOL.md` (only if a signal field must change; its own commit), README (its subsection). Tests: new `test/hooks_answers_test.rb`, new `test/hooks_poll_test.rb`.
- **Decided before this slice starts** (overview P1, P4; owner answers O2 and O4).

**Job:** When the owner 👍s an option, or 👍s a comment of their own, on a forwarded question from their phone, the agent receives the answer as if the owner had typed `wf reply`, observed via the agent's next message in a fake-agent run, and `wf show` reading `answered picked: Spaces  via github (octocat)`.

## Goal

Pitch decisions 2, 10, 11 and 13: the rules that turn remote signals into one signed owner answer, applied once, in the core, and an answer to a run that isn't live held until it is.

## Behavior

- **The poll phase** (after forwarding): one `poll` call with every open (not closed) item of the hook, `items: [{key, ref}]`. The result's `signals` (P1: `comment` and `thumbs_up`) go to `Hooks::Answers`. An item that already holds a `pending` answer is decided again by each poll (see Decisions, "Held answers").
- **`Hooks::Answers.decide(signals, whitelist:, options:)`**, pure, per key, over every signal the item has (not only this pass's: the service keeps them, and order comes from their `at`). Candidate answers, each completed at a time:
  - a whitelisted 👍 on one of wf's option comments (`option` N, valid for the question): a **pick** of option N, completed at the 👍's `at`. Its note is the same person's own comments (not option comments) with `at` before the 👍, in order, joined by a blank line; none: no note. Comments after the 👍 are not part of it.
  - a whitelisted 👍 on a comment the same person wrote: an answer **outside the options**, the comment's text and no pick, completed at the 👍's `at`.
  - on a question **without options** only: a whitelisted person's comment by itself, completed at its own `at`.
  The earliest completed candidate is the answer (owner decision 11). Everything else is ignored and noted: a 👍 or comment from someone not on the whitelist (`not on the whitelist`); a whitelisted 👍 on someone else's comment that is not an option (`a 👍 on another person's comment answers nothing`); later candidates (`an answer was already taken`). On a question with options a bare comment is neither an answer nor noted: it may yet be a note or be 👍'd. Authors are compared ignoring case. Returns `{answer: {text, pick, author, url, at} | nil, ignored: [...]}`.
- **`Actions::Reply` and "other":** a 👍 on one's own comment is recorded with `pick: nil` and the comment as `text`, exactly as `wf reply "<text>"` (`lib/wf/actions/reply.rb:59`, `:69`). On a question with options, `Render.answer` (`lib/wf/render.rb:56`) already delivers that as none of the options, with the instruction to reconsider (structured-questions 03). Nothing in `Actions::Reply` changes for it.
- **Recording:** if the question's run is live (`Store#live?`), `Actions::Reply.call(store:, run:, text:, key:, pick:, via: {hook, author, url})` on the question's root (from the state entry). `Ok`: done (05 closes the item). `Rejected` because the question was already answered: treated as answered (05 closes it with the local outcome). Any other `Rejected`: noted in `ignored` with the message's first line; the item stays open for 05 to close once the question has ended.
- **Holding (owner answer O4):** if the run is not live (stale or paused), the answer is stored as the item's `pending: {text, pick, via, at}` and not recorded, and the item stays open. Each pass, an item with `pending` is tried again first: once the run is live and the question is still the open, unanswered one, it is recorded as above and `pending` is cleared. While an answer is held, new signals on that item are ignored and noted (`an answer is already held`). If the question ends first, 05 closes the item and drops the held answer with a note.
- **Ignored notes:** appended to state `ignored` as `{key, author, why, at}`, keeping the last 20, each signal noted once (by its comment or 👍 identity).
- **The owner key:** the pass already has it (02). The daemon's copy reads it at the same path; see the overview's Prerequisites.

## Tests

- `test/hooks_answers_test.rb` (pure):
  - a whitelisted 👍 on option 2 picks it, without a note;
  - an earlier comment by the same person becomes the note, and a later one is not part of it;
  - another whitelisted person's earlier comment is not the note;
  - a 👍 on one's own comment is an answer outside the options;
  - on a question with options, a bare comment answers nothing; on a question without options, it answers, and a 👍 on one's own comment works there too;
  - two completed answers: the earlier one wins and the later is noted;
  - a non-whitelisted 👍 is noted; a whitelisted 👍 on another person's non-option comment is noted;
  - authors match case-insensitively; an out-of-range option is ignored.
- `test/hooks_poll_test.rb` (fake adapter and a fake-agent run, as `test/ask_runner_test.rb`):
  - a scripted 👍 on an option is recorded as a signed `question.answered` with `pick` and `via`, and delivered to the agent;
  - a 👍 on one's own comment is delivered as none of the options;
  - the same signals in the next pass record nothing twice;
  - a 👍 for a run that is not live stores `pending` and records nothing; once the run is live, the next pass records it and clears `pending`;
  - a non-whitelisted 👍 leaves the question open and adds one `ignored` entry.

## Done when

A scripted comment then 👍 on option 1 from `octocat` records `question.answered{question, text_ref (the comment), pick: "Spaces", via: {hook: "fake", author: "octocat", url}}` signed with the owner key. The fake agent receives `picked: Spaces` with the note. A bare comment on a question with options records nothing. A 👍 while the run is stale is held and recorded once the run is live. A 👍 from `mallory` is noted in the state's `ignored`. `rake test` passes.

## Decisions (made while building)

- **Size:** ~160 lines of code in `lib/`, under the split point, so the hold stays in this slice. The poll phase is its own file, `lib/wf/hooks/poll.rb`; `pass.rb` gains one call.
- **State, per item:** `pending: {text, pick, via: {hook, author, url}, at, since}` (`pick` is the option's number or null, `at` when the answer was completed); `noted: [signal ids]`, so a signal is noted once (`comment:<id>`, `thumbs_up:<comment_id>:<by>`); `first_seen: {"<comment_id> <by>": at}`, only for 👍s sent with `at_is_poll_time`. A 👍 no longer reported loses its `first_seen`, so giving it again is a new 👍.
- **State, per hook:** `ignored: [{key, author, why, at}]`, the last 20, newest last; `at` is when wf noted it. `State#ignored` reads it (slices 11 and 12); `State#ignore!(key, id, author:, why:, at:)` adds to it, once per `id` when guarded by `State#noted?(key, id)`.
- **`why`:** from this doc: `not on the whitelist`, `a 👍 on another person's comment answers nothing`, `an answer was already taken`, `an answer is already held`. Also, approved by the owner: `the question was already answered` (in wf, or through another hook), `the question was already closed` (its step or run ended). Any other refusal is the first line of `wf reply`'s message.
- **Noting a signal does not bar it from answering:** someone whitelisted after their 👍 was noted is answered on the next pass.
- **`via.url` is the remote item's** (pitch decision 16, PROTOCOL.md), so `decide`'s answer carries no `url`.
- **"Before" is strict:** a comment with the same `at` as the 👍 is not its note. A comment without text (an image alone) answers nothing, so it cannot block a later answer.
- **`at_is_poll_time`** is in PROTOCOL.md.
- **Signals from nobody** (a null `author` or `by`: a deleted or system account) and of an unknown kind are left alone; any other malformed signal is the hook failing, `poll: not a signal: <its JSON, 80 chars>`.
- **An item the poll could not read** (a review finding): `poll` may carry `errors: {key => message}` (PROTOCOL.md). Those items are left as they were, the others' signals count, and the hook is failing with the first message. An item with a malformed signal is taken the same way. A result with no `signals` list (`poll: no signals`), or `errors` that is not an object (`poll: errors is not an object`), is a failed poll. A failed poll does not stop the closes.
- **Held answers follow the person's latest choice** (owner decision; replaces "tried again first" and "new signals on that item are ignored" under Behavior). Every poll that reads the item decides it again, until the answer is recorded: a moved 👍 changes it, a removed one withdraws it (not noted), and leaving the whitelist drops it. The holder's (its author's) own newest 👍 wins, even while their earlier 👍 is still there; one already in place when the hold started is not newer (`pending.since`, the time of the holder's last answer then). Only a 👍 counts as newer (owner decision): on a question without options the holder's later bare comment ("thanks!") changes nothing. They change it by 👍ing that comment, or by deleting the first one, when their earliest remaining answer is taken. Nobody else's replaces it (decision 11): theirs is noted, `an answer is already held`; the holder's own other answers are not noted. If the holder withdraws, the earliest remaining answer takes over, and its author holds. Not held, the first completed answer wins as before. Answers at one time go by their signal's id, so a held one does not flip between polls. So what is signed is what the same pass's signals say; while the poll fails, or could not read the item, the answer stays held even if the run is live. A deleted item (`gone`) has no signals any more: its held answer is recorded as it is, unless its author has left the whitelist (noted as `held answer dropped: not on the whitelist`). An edited comment counts as it reads at poll time.
- **UTF-8:** wf reads the state file and an adapter's output as UTF-8 whatever the locale.
- **For 05:** an item whose question ended keeps its `pending` for the close phase to drop and note; setting `closed_at` takes the item out of `poll`. Until then, late answers are noted.
- **An answer can't land on a newer question** (a review finding): the poll phase gives `Actions::Reply.call` the question's id (`question:`), and one that is no longer the run's open question is refused (67, `wf: question r-3f2a:9 is no longer open in run r-3f2a.`). The event is appended only if the log still ends where it was checked (`Store#append(after:)`, under the log's lock); if it grew, it is checked again. `wf reply` and the TUI pass no `question:` and are unchanged.

## Deployment

Not applicable: a local change. Answers come in only when the owner has configured a hook and runs a pass.
