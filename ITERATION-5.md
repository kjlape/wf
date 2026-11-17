# Iteration 5: a judged bounce from review back to build

Status: proposed, not started. Written 2026-11-17 after iteration 4 (`ac6a9ac`).

## Goal

The roadmap row (brief §13):

| # | Adds | Seam it proves | Done when |
|---|---|---|---|
| 5 | A `judge` guard that bounces review back to build | Recorded judgments, first typed exit | An AT with a judged bounce |

After `review` reports, the workflow asks a yes/no question: "does the review ask for changes?" A yes sends the run back to `build`, in dev's existing tab. A no lets the default edge end the run. The question is part of the workflow, not the reviewer's prompt, and the answer is a recorded event. The guard reads that event and never asks again. This is rung R1. It is also the decision that iteration 9 promotes to a script.

## What a workflow looks like

```ruby
agent :dev,      launch: "claude"
agent :reviewer, launch: "claude"

workflow :fix do
  step :build,  by: :dev,      prompt: "Implement the request."
  step :review, by: :reviewer, prompt: "Review the change for correctness." do
    on :done, to: :build, requires: judge("Does the review ask for changes to the code?")
  end
end
```

That is two lines more than AT-6, and it keeps the brief's promise: externalizing a decision adds a step's edges, and promoting it later is a one-line change to `requires:`. The hello-world stays at 4 lines, because a step with no block keeps its default edges.

Edge evaluation follows seam 2. A step's declared `on` clauses come first, in declaration order, followed by its default edges. The first clause whose trigger matches and whose guards all pass wins. An unguarded clause is the default.

## What already works and what doesn't

Already in place:
- `Edge(trigger, target, guards)` exists. The runner picks the first edge with `guards.empty?`.
- `step.entered` already carries `guards: []` and `round: 0`.
- The dev session is reused when the run returns to `build` (`session_for`).
- Iteration 4's `## Earlier steps` puts the review text into dev's next prompt. `completed` lists build, review, then build again, so the bounce carries the reviewer's feedback with no extra work.

Missing:
1. **The stale `WF_STEP` (LEAKS #4) is now one step away.** AT-7 itself dodges it, because dev re-enters `build` and still holds `WF_STEP=build` from launch. But the first workflow where one role performs two different steps (`build`, then `fix_review`) breaks, and `test/runner_test.rb` pins the bug. The owner agreed to option (a) in iteration 4 (decision D): drop `WF_STEP` from the agent contract, and have the write path post for the step the projection says the author's role is performing. This goes first.
2. **DSL:** a step block with `on <exit>, to: <step|:done|:blocked>, requires: <guard>`, and `judge("<question>")` as the first guard. Validation names the file and line. The trigger must be one of the step's exits, the target a step or terminal, and the guard a known kind. Graph checks (reachable, a path to the end) include the declared edges.
3. **Judgment events and the write path.** See decisions A and B.
4. **The runner evaluates guards.** A judge guard runs a judgment turn, waits for the recorded answer, and passes on `yes`. Every evaluated guard is listed in `step.entered.guards`.
5. **The fake adapter needs nothing new.** A judgment is one more prompt in the role's `on_prompt` queue, answered by a `post:`. `post:` gains a `type:` key (default `step.reported`), so the fake can post a judgment.

## Decisions for the owner

### A. What bounces: a judge guard, a typed exit, or both? (blocking)

The roadmap names both "a judge guard" and "first typed exit".

- **(a) Recommended. A judge guard on `done`. The judgment's `yes`/`no` is the first typed result.** The reviewer reports `done` with free text, as in AT-6, and the workflow asks the question. The answer vocabulary (`yes`, `no`) is declared by the guard and checked by the write path, exactly as exits are. That keeps one place where vocabularies are checked (seam 3). `emits:` waits until a step needs typed exits with payloads.
- **(b) A typed exit only.** `step :review, ..., emits: [:changes]` and `on :changes, to: :build`. This is smaller and needs no judgment event. But the decision stays inside the reviewer's prompt ("post changes if…"), and seam 5 goes unproven. Iteration 9 would have nothing to promote.
- **(c) Both:** typed exits on review plus a judge guard. This is the full R1 row, but it builds two mechanisms where one AT needs one. (a) can add `emits:` later with a one-line change.

Owner:

### B. Who answers the judgment? (blocking)

Seam 5 allows "a yes/no follow-up turn typed into the same session, or another agent".

- **(a) Recommended. The same session.** After review's turn ends and the reviewer goes idle, the runner types the question into the reviewer's tab. The reviewer answers with `wf judge yes "<why>"` or `wf judge no "<why>"`. This adds no extra tab, and the agent that wrote the review is the one best placed to say what it asked for. Self-grading is acceptable at R1, because R1's guarantee is that the decision is visible and recorded, not that it is right.
- **(b) Another agent:** `judge("…", by: :judge)` with a declared `judge` role in its own tab. That is a third tab and a third prompt per run. It can be added later as an option, without changing the event shape.

Owner:

### C. Judgment event shape (blocking; recommendation below)

Three new event types (the core change for this iteration, logged in LEAKS):

| Type | Author | Payload |
|---|---|---|
| `judgment.asked` | runner | `step`, `role`, `question`, `guard` (e.g. `review.on.0`), `cause_ref` (the `step.reported` being judged), `prompt_ref`, `attempt` |
| `judgment.reported` | **agent** | `step`, `answer` (`yes` \| `no`), `text_ref` |
| `judgment.ended` | runner | `step`, `guard`, `outcome` (`reported` \| `no_result` \| `error`) |

`step.entered.guards` then lists each guard the runner evaluated for that transition, including ones that failed:
`[{kind: judge, guard: review.on.0, question: "…", answer: yes, ref: "#21"}]`.

Authority works like `step.reported`. An agent-authored `judgment.reported` is accepted only when a judgment is open, the author's role is the one asked, and no answer has been accepted for it yet. Anything else is inert and recorded as an anomaly. The write path dry-runs against the projection, as it does today. `wf judge yes|no [text]` is an alias for `wf post judgment.reported answer=<x> [text]`. The exit codes stay as they are: 65 now also covers an answer outside `yes`/`no`, and a type other than `step.reported` or `judgment.reported`.

A judgment is not a turn. `turns` keeps counting step turns only, and projection `to_h` keeps its shape. Open question for the owner: should `to_h` list judgments? I recommend no for now. `wf status` would print them from the events.

Owner:

### D. No answer to a judgment (non-blocking)

Recommendation: handle it like a turn with no result. Send a reminder prompt, retry up to `no_result_retries` times, then end the run `blocked` with reason `no_judgment`. Never treat a missing answer as `no`. Failing closed matters, because "no" here means "ship it".

Owner:

### E. Rounds and a loop cap (non-blocking)

A bounce can now repeat forever: review keeps asking for changes and dev keeps building. Round counters, limits and `exhausted` belong to iteration 6.

Recommendation: keep `round: 0` everywhere and add no cap in iteration 5. AT-7 bounces once, and the owner watches live runs and can press Ctrl-C (the run ends `interrupted`). The alternative is a fixed, unconfigurable cap (for example, a step entered 5 times ends the run blocked, reason `loop`). That is a small piece of iteration 6 built early, and iteration 6 would replace it.

Owner:

### F. dev's prompt on re-entry (non-blocking)

Recommendation: no new prompt template. Re-entering `build` sends `Render.turn` again, and its `## Earlier steps` now includes the first build and the review that asked for changes. This is a workflow-structure question, not prompt tuning (brief rule 1), so the smallest choice stands.

Owner:

## The AT

`acceptance/007-judged-bounce/`, with the workflow above. The fake plays both roles:

```yaml
roles:
  dev:
    on_prompt:
      - [ {status: busy}, {post: {exit: done, text: "Added the button."}}, {status: idle} ]
      - [ {status: busy}, {post: {exit: done, text: "Renamed copyBtn."}}, {status: idle} ]
  reviewer:
    on_prompt:
      - [ {status: busy}, {post: {exit: done, text: "Rename copyBtn to copyButton."}}, {status: idle} ]
      - [ {status: busy}, {post: {type: judgment.reported, answer: "yes", text: "It asks for a rename."}}, {status: idle} ]
      - [ {status: busy}, {post: {exit: done, text: "Looks correct."}}, {status: idle} ]
      - [ {status: busy}, {post: {type: judgment.reported, answer: "no", text: "No changes asked."}}, {status: idle} ]
```

Expected events, abridged:

```
step.entered      start → build
session.opened    dev, fake-tab-1
… dev turn 1 …    step.reported build done
step.entered      build → review
session.opened    reviewer, fake-tab-2
… reviewer turn 1 …  step.reported review done "Rename copyBtn…"
turn.ended
judgment.asked    review.on.0, role reviewer, cause #<review report>
judgment.reported [agent:RUN/reviewer] yes
judgment.ended    reported
step.entered      review → build, trigger done, guards [judge yes]      ← the bounce
… dev turn 1 (no new session.opened; prompt's Earlier steps has the review) …
step.entered      build → review
… reviewer turn 1 … step.reported review done "Looks correct."
judgment.asked / judgment.reported no / judgment.ended
step.entered      review → done, trigger done, guards [judge no]
run.ended         done
```

Expected projection: `state: done`, `turns: 4`, two sessions, `result: "Looks correct."`, `anomalies: []`.

### Unit tests (not ATs)

- `WF_STEP` is gone from the agent env. A same-role second step posts successfully. This replaces the test that pins the stale-`WF_STEP` bug.
- A post by a role that is not performing the current step is rejected with 67, and the message names the current step.
- `wf judge` exit codes: `maybe` gives 65. An answer with no open judgment, or from the wrong role, gives 67. A second answer gives 67.
- Projection: an agent `judgment.reported` with no open judgment is inert and recorded as an anomaly, and an agent-authored `judgment.asked` is inert.
- A judgment with no answer is retried and then ends the run blocked with reason `no_judgment`. It never falls through to `done`.
- Edge order: a declared clause beats the default edge, the first passing clause wins, and a `judge` is only asked when its clause's trigger matches.
- DSL errors name the file and line: an unknown trigger, an unknown target, a guard that isn't a guard, `on` outside a step block, and `judge` with an empty question.
- The edges an `on` clause adds are included in the reachability and path-to-end checks.

## Out of scope

- Round counters, limits, `exhausted` and blocks: iteration 6 (see E).
- An owner answering a block: iteration 7.
- `emits:` with payload schemas, unless A(c) is chosen.
- A judge played by another agent, unless B(b) is chosen.
- Script guards (`requires: covered(...)`) and promotion ATs: iteration 9.
- Parallel steps, and closing tabs.

## Work order

1. Drop `WF_STEP` from the agent contract (decision D from iteration 4). The write path resolves the step from the projection and the author's role. Update the pinned-bug runner test, plus DECISIONS and LEAKS #4. AT-1 to AT-6 must pass unchanged.
2. DSL: the step block, `on`, `requires:` and `judge`, with validation and graph checks. Default edges come after declared ones.
3. Events, projection and authority for judgments (decision C). `wf judge`, and the write path's type and answer checks.
4. Runner: guard evaluation, the judgment turn, reminders and `no_judgment`, and `step.entered.guards`. The fake's `post: {type:}`.
5. Write AT-7 and get it to pass. Then the unit tests above.
6. A real demo in `tmp/demo`: a reviewer asks for one change, dev makes it in the same tab, and the second review passes.
7. Update README, DECISIONS and LEAKS. Stop and report.
