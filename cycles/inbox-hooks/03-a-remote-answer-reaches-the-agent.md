# 03: a remote answer reaches the agent

Status: not started.

- **Depends on:** 02, 04. **Parallel with:** 05, 07, 09, 10, 11, 12 (wave 2). **Lane:** A.
- **Size:** M, est ~180 LOC (bottom-up ~120 × 1.5: the poll phase ~20, the answer rules ~60, recording ~20, ignored notes and refusals ~20; analogue: structured-questions 02, `wf reply --pick`). **Axis:** workflow step (the inbound half).
- **Files:** new `lib/wf/hooks/answers.rb`, `lib/wf/hooks/pass.rb` (poll phase), `lib/wf/hooks/state.rb` (`ignored`, `refusal`), `adapters/PROTOCOL.md` (only if a signal field must change; its own commit), README (its subsection). Tests: new `test/hooks_answers_test.rb`, new `test/hooks_poll_test.rb`.
- **Decided before this slice starts** (overview P1, P4; open item O2's default: a pick and a comment count as one answer only when seen in the same poll pass).

**Job:** When the owner 👍s an option or comments on a forwarded question from their phone, the agent receives the answer as if the owner had typed `wf reply`, observed via the agent's next message in a fake-agent run, and `wf show` reading `answered picked: Spaces  via github (octocat)`.

## Goal

Pitch decisions 2, 10, 11 and 12 (its refusal half): the rules that turn remote signals into one signed owner answer, applied once, in the core.

## Behavior

- **The poll phase** (after forwarding): one `poll` call with every open (not closed) item of the hook: `items: [{key, ref}]`. The result's `signals` go to `Hooks::Answers`.
- **`Hooks::Answers.decide(signals, whitelist:, question:)`**, pure, per key, over the signals of this pass:
  - a signal whose author is not on the whitelist (compared ignoring case) is ignored, noted `not on the whitelist`;
  - among whitelisted signals, ordered by `at`: if any is a `pick` (a valid 1-based `option` of the question), the earliest pick wins; the same author's comments in this pass become its note (joined by a blank line, in order); otherwise the earliest comment is the answer;
  - every other whitelisted signal of the pass is ignored, noted `a reply was already taken`;
  - a pick on a question without options, or an out-of-range option, is ignored and noted.
  Returns `{answer: {text, pick, author, url} | nil, ignored: [...]}`.
- **Recording:** `Actions::Reply.call(store:, run:, text:, key:, pick:, via: {hook, author, url})` on the question's root (from the state entry) and run. `Ok`: the item is done for this slice (05 closes it). `Rejected` because the question was already answered: treated as answered (05 closes it with the local outcome). `Rejected` for anything else (the run is not live, the step moved on): stored as the item's `refusal` (the message's first line) for 05 to close with; not a hook failure.
- **Ignored notes:** appended to state `ignored` as `{key, author, why, at}`, keeping the last 20, each logged once (a signal already noted, by its `url`, is not noted again).
- **The owner key:** the pass already has it (02). The daemon's copy reads it at the same path; see the overview's Prerequisites.

## Tests

- `test/hooks_answers_test.rb` (pure): a whitelisted pick; a whitelisted comment; a pick plus the same author's comment in one pass is a pick with a note; a pick plus another whitelisted author's comment: pick wins, comment ignored; two picks: the earliest; a non-whitelisted pick ignored; case-insensitive authors; an out-of-range option ignored.
- `test/hooks_poll_test.rb` (fake adapter and a fake-agent run, as `test/ask_runner_test.rb`): a scripted pick recorded as a signed `question.answered` with `pick` and `via`, delivered to the agent; a comment recorded without a pick; the same signal in the next pass records nothing twice; a signal for a run that is not live stores the refusal and records nothing; a non-whitelisted signal leaves the question open and adds one `ignored` entry.

## Done when

A scripted 👍 from `octocat` on option 1 records `question.answered{question, text_ref, pick: "Spaces", via: {hook: "fake", author: "octocat", url}}` signed with the owner key, the fake agent receives `picked: Spaces`, a signal from `mallory` records nothing and is noted in the state's `ignored`, and `rake test` passes.

## Deployment

Not applicable: a local change; answers come in only when the owner has configured a hook and runs a pass.
