# Cycle: agents ask the owner mid-turn

Status: done (01, 02 2026-11-18; 03 r-57ce). Written 2026-11-18. Roadmap cycle 4 (`ROADMAP.md`).

## Goal

An agent that needs the owner's decision can ask without ending its step. Today the only way is `wf blocked`, which ends the step: in `fix` and `gated` that ends the run blocked, and in `cycle` it costs a `question_N` owner step and a fresh build turn. The roadmap's ask: `wf ask "<question>"`, shown in the TUI, with the owner's answer typed back into the agent's tab when it is idle. It cannot block until answered, because Claude's Bash tool times out on long commands (2 minutes by default, 10 at most), and the owner may take an hour.

What stands in the way today:

- **An idle agent without a result is a failed turn.** `Executors::Agent#watch_turn` returns `:no_result` on the idle edge when nothing was reported, and the agent is reminded, then the run ends blocked (`no_result`) after `no_result_retries`. An agent that asks and stops to wait would be reminded at once.
- **The write path takes one event type.** `WritePath::TYPES` is `step.reported`, and the projection records every other agent-authored event as an anomaly ("may not write").
- **The owner can only answer steps.** `Actions::Answer` needs an open owner turn and an exit. There is nothing to answer a question with, and no event for it.
- **Nothing shows a question.** The inbox has `waiting`, `blocked` and `stale`; the run view shows steps and anomalies.
- **Nothing types into a tab mid-turn.** The runner sends a prompt at `turn.started` and a reminder after `no_result`, and nothing else.

The cycle is complete when:
1. An agent inside a run can `wf ask "<question>"`, which records the question and returns at once. While it is open, the agent going idle is not a missing result: the runner waits.
2. The owner sees the question in `wf inbox` and the TUI, and answers it with `wf reply` (or the TUI's form), signed like `wf answer`. The runner types the answer into the agent's tab once the agent is idle, and the turn goes on.
3. A question never outlives its step: when the step ends, the question is closed, the inbox drops it and a late reply is refused.
4. A real `wf run fix` in herdr has asked, been answered from the TUI, and delivered.

## How the cycle runs

The same rules as `cycles/archive/tui-mvp/00-overview.md`, "How the cycle runs":
- one `wf run fix` per iteration, in order;
- touch only `lib/`, `test/`, `exe/`, `acceptance/` and the docs, never `workflow.rb` or `bin/`;
- test-first, with a commit per step;
- set the iteration's `Status:` line when it is done;
- record small choices in DECISIONS, and new event types in LEAKS (as §18 and §19 did).

```sh
bin/cycle use ask-the-owner
bin/cycle run next     # one iteration, or:
bin/cycle run all      # every iteration in one unattended run (03 stops at an owner checkpoint)
```

Runs are parallel now (cycle 3), so a quick `wf run fix` can run beside this cycle.

**AT rule:** AT-1 to AT-7 must pass unchanged. They check prompts with `prompt_includes`, so a new line in the turn prompt does not break them. 01 adds AT-8. If an iteration finds it needs to change AT-1 to AT-7, it stops and runs `wf blocked` (brief rule 4).

## Iterations

| # | Iteration | Delivers |
|---|---|---|
| 01 | [ask and reply](01-ask-and-reply.md) | `wf ask` and `wf reply`, three event types (`question.asked`, `question.answered`, `question.delivered`), the runner waiting on an open question and typing the answer in when the agent is idle, the question closing with its step, and AT-8 |
| 02 | [questions in the inbox and the TUI](02-inbox-and-tui.md) | An `asked` inbox entry, `wf reply` with no `--run` picking the one open question, the TUI's reply form, the question on the run view, README |
| 03 | [a real question, answered](03-a-real-question.md) | A real `wf run fix` in herdr asks, the owner replies from the TUI, the answer reaches Claude's tab, and the run delivers. A dogfood check, not a code change |

01 must come first. 02 needs 01's events. 03 needs both.

## Decisions for the owner

### A. How the owner answers a question (non-blocking)

- **A1 (recommended): a new command, `wf reply [--run <id>] <text>`.** A question has no exits, so it does not fit `wf answer <exit> [text]`. `Actions::Reply` shares the key loading, signing and checks with `Actions::Answer`, and the TUI calls it the way it calls `Answer`.
- **A2: `wf answer --question [--run <id>] <text>`.** One owner command, but `wf answer`'s arguments then mean two things, and its no-`--run` picking has to choose among steps and questions at once.

Owner: A1 (2026-11-18).

### B. What the agent does after it asks (non-blocking)

- **B1 (recommended): it may stop and wait, or keep working.** The turn prompt says: run `wf ask`, and if you cannot go on without the answer, stop; the answer arrives as your next message. If it keeps working and reports first, the question closes unanswered (C). The runner types the answer only when the agent is idle, so it never interrupts.
- **B2: it must stop after asking.** Simpler to explain, but an agent with other work to do sits idle for nothing.

Owner: B1 (2026-11-18).

### C. When the step ends with the question open (non-blocking)

Recommendation: the question belongs to the step it was asked in, and closes when the run leaves that step, derived in the projection from `step.entered` (no event). The inbox drops it, and `wf reply` refuses: `wf: run <run> has no open question (it was asked in step <step>, which has ended)`. The alternative, keeping it open across steps, means an answer typed into a later step's turn that never asked.

Owner: as recommended: the question closes with its step (2026-11-18).

### D. Who can ask (non-blocking)

The roadmap says "an agent or a script". Recommendation: agents only, in this cycle. A script reports through its exit code and has no tab for an answer to be typed into. A script that needs the owner can already exit 2 (`escalate`), and the workflow's Ruby can ask with an owner step. `wf ask` from a script step (no `WF_ROLE`) is refused with that advice.

Owner: as recommended: agents only (2026-11-18).

### E. How many open questions (non-blocking)

Recommendation: one per run at a time. Only one turn is open at a time, and a second question before the first is answered is refused (`wf: this run already has an open question (asked at #<seq>); wait for the answer`). Several open questions would need ids in `wf reply` and an order in which to type the answers.

Owner: as recommended: one open question per run (2026-11-18).

### F. `cycle`'s `question_N` (non-blocking)

`workflow.rb`'s `cycle` tells dev to run `wf blocked` with a question, which goes to `question_N`. After this cycle, the turn prompt also offers `wf ask`. Recommendation: leave `workflow.rb` alone in this cycle (it is the gate, and the owner merges gate changes by hand). Once 03 has shown `wf ask` working, a later fix can replace `question_N` with the turn prompt's `wf ask`.

Owner: as recommended: leave `workflow.rb` alone in this cycle (2026-11-18).
