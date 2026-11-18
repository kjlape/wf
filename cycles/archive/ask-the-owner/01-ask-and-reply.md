# 01: ask and reply

Status: done (2026-11-18).

## Goal

An agent asks the owner a question in the middle of its turn and gets the answer typed into its tab, without ending its step. This iteration is the whole path on the command line: `wf ask`, `wf reply`, the events, the runner waiting and delivering, and AT-8. The inbox and the TUI come in 02.

## Behavior

- **`wf ask "<question>"`** (agent; text from the arguments or stdin, like `wf done`). It uses the agent env contract (`WF_STATE_DIR`, `WF_RUN`, `WF_ROLE`) and the write path's codes. It appends one agent-authored `question.asked{step, turn, text_ref}`, prints its event id and returns at once. Refused, with nothing recorded, when:
  - the env contract is missing (64, as `wf post`);
  - the workflow has no `human :owner`: `wf: this run has no owner to ask; if you cannot go on, run wf blocked "<why>"` (65);
  - `WF_ROLE` is not the open turn's role, no turn is open, or the run is not live (67, the same wording as `Projection.report_rejection` where it applies);
  - the run already has an open question (decision E): `wf: this run already has an open question (asked at #<seq>); wait for the answer` (67);
  - the text is empty or over `Store::BLOB_CAP` (66).
- **The projection** accepts `question.asked` by the same authority rule as an agent `step.reported` (current step, live, open turn, the author's role is the turn's role, no result accepted yet), and also requires no open question. It sets `State#question` to `{seq, id, step, turn, text_ref, answer_ref: nil, delivered: false}`. Anything else is an anomaly, as now.
  - `question.answered{question, text_ref}`, owner-authored and signed: accepted when it is verified, `question` is the open question's id, and it has no answer yet. It sets `answer_ref`.
  - `question.delivered{question}`, runner: sets `delivered: true`.
  - `step.entered` clears `question` (decision C). A turn ending does not: a reminder turn in the same step still waits for the answer.
- **`wf reply --run <id> <text>`** (owner; decision A1). `Actions::Reply`, built like `Actions::Answer`: it loads the key, checks the run is live, has an open question, is bound to this key, and that the text is not empty and within `BLOB_CAP`, then appends a signed `question.answered`. The no-`--run` form comes in 02; here, without `--run`, it is `usage: wf reply --run <id> <text>` (64). Refusals: `wf: run <run> has no open question.` (67), or, when the question closed with its step, `wf: run <run> has no open question (it was asked in step <step>, which has ended).` (67); the key and liveness refusals word as `wf answer`'s do.
- **The runner** (`Executors::Agent#watch_turn`):
  - On the idle edge with no accepted report: if the run has an open question that is not yet delivered, it does not return `:no_result`. It keeps polling.
  - When the open question has an answer, is not delivered, and the agent's status is `idle` (or `unknown`, for an adapter without status): it sends `Render.answer(question:, answer:, step:)` with `adapter.send_text`, appends `question.delivered{question}`, and goes on watching the same turn. An idle edge after that with no report is `:no_result` as today.
  - The turn timeout (`turn_timeout`, which applies to `unknown` status) does not run while a question is open and undelivered, and starts again from the delivery.
  - It prints `wf: <role> asks: <first line>` when it sees a question, and `wf: answer delivered to <role>` after delivering.
- **Prompts** (`Render`):
  - `Render.turn` adds one line under "How to finish", only when the run binds an owner: `To ask the owner something without ending this step, run:  wf ask "<question>"  (if you cannot go on without the answer, stop; it will arrive as your next message)`.
  - `Render.answer` is the delivered text: `## The owner's answer`, `You asked: <question>`, the answer, then `Continue step "<step>".` and the same finish lines as the turn prompt.
- **`wf show` and `wf status`** print the open question: `asked:    <role>: <first line> (#<seq>)`, and `answered, not yet delivered` or `delivered` after it.
- **The fake adapter** gains an `ask` action (`{ ask: { text: "..." } }`, posted with the tab's env, like `post`). The AT harness's `owner:` script gains `on_question:` entries, played through `Actions::Reply` when a question opens, the way `on_turn:` plays owner answers.
- **LEAKS** gets §21 for the three new event types, and USAGE and README get `wf ask` and `wf reply`.

## Tests

- Write path: `wf ask` records `question.asked`; each refusal above records nothing and exits with its code.
- Projection: a question is open after `question.asked`, answered after a verified `question.answered`, delivered after `question.delivered`, and closed after `step.entered`. A second ask, an ask from the wrong role or outside a turn, an unsigned or wrong-key answer, and an answer to a closed question are anomalies.
- `Actions::Reply`: records a signed answer; refuses with no open question, a closed question, the wrong key, a dead run, empty text.
- Runner, with the fake adapter:
  - ask, go idle, owner replies, the answer is typed in, the agent reports `done`: one turn, no reminder, no `no_result`.
  - ask, keep working, report before any reply: the step ends `done`, the question closes, and a later `wf reply` is refused as closed.
  - an answer that arrives while the agent is busy is not typed until it is idle.
  - with an adapter without status, the turn timeout does not fire while the question is open.
- **AT-8: dev asks the owner mid-turn.** Workflow: `human :owner`, one `build` step by `dev`. dev: busy, ask "Use tabs or spaces?", idle; owner (`on_question:`): reply "Spaces."; dev's next prompt includes "Spaces." (`prompt_includes`); dev: busy, done "Used spaces.", idle. Expected events include `question.asked`, a signed `question.answered`, `question.delivered`, then the accepted `step.reported`, with one `turn.started` and no `no_result`. Projection: `state: done`, `turns: 1`.
- AT-1 to AT-7 pass unchanged.

## Done when

`wf ask` and `wf reply` work end to end with the fake adapter, AT-8 passes, the README documents both, and `rake test` passes.
