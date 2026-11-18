# 02: adopt the open turn

Status: done. An agent's open turn is adopted or, with its tab gone, replaced; `Adapter#adopt`; AT-11; tests in `test/resume_test.rb` and `test/herdr_adapter_test.rb`. Choices as built are in DECISIONS (cycle resume 02).

## Goal

When the runner dies while an agent is working, which is most of a run's time, the resumed run picks up the agent's tab where it is. It does not open a second dev tab, and it does not type the prompt in again. In r-2d68 a build turn ran for many minutes. Losing the runner there should cost nothing but the minutes it was down.

## Behavior

- **01's refusal for a started step is lifted for agent steps.** It stays for script and owner steps until 03.
- **Sessions from the log:** before the open step is performed, the runner reads each role's latest `session.opened` (`tab_id`, `pane_id`). For the open step's role:
  - **The tab is there and its agent runs** (`adapter.tab_exists?` and a live pane, see below): the runner appends `session.opened` with the recorded `role`, `command`, `cwd`, `tab_id`, `pane_id` and `label`, and `adopted: true`. The session's handle is that tab. The fold treats it as the same tab: an adopted `session.opened` keeps the role's `last_turn` (`lib/wf/projection.rb:257`), so `## Earlier steps` still sends only what is new (prompt-shaping 01).
  - **The tab is gone, or its agent has exited:** the role gets a new tab through `session_for`, as a first turn does. `session.opened{adopted: false}` resets `last_turn`, so the new tab is shown every earlier result (decision G).
  - Other roles' tabs are adopted the same way when their next step needs them. `session_for` checks the log before launching.
- **The open turn:**
  - Its `turn.started` is recorded and its tab is adopted, so the runner watches it without sending the prompt again. `Executors::Agent#call` starts in `watch_turn` at the recorded turn number, with the timeout starting from now.
  - If a report for that turn was accepted before the runner died, it is taken at once, as `watch_turn` does on its first poll.
  - If the agent is idle with no report (it posted while the run was stale, and was refused), the turn ends `no_result` and the usual reminder follows (decision D1). The runner says `<role> finished while no runner listened; reminding`.
  - With a new tab, the open turn is ended (`turn.ended{outcome: "error", message: "tab lost while no runner ran"}`) and a new turn starts with the full prompt. It does not count against `no_result_retries`.
- **The herdr adapter's `alive?` for an adopted pane** (`lib/wf/adapters/herdr.rb:143`): a pane the adapter is told is adopted counts as running only when its foreground process is not the shell. There is no new-tab grace (overview risk 1). The fake adapter's tabs persist across runners in one test, so it needs no change, but `alive: false` tabs must be scriptable for the gone-agent case.
- DECISIONS records which `session.opened` fields an adopted one repeats. LEAKS §6 gets an addendum: a tab launched without a `session.opened` is still not adopted.

## Tests

- `test/resume_test.rb`:
  - stopped mid-turn, the agent then posts nothing and goes idle: `session.opened{adopted: true}` with the same tab id, no second `turn.started` for turn 1, then `turn.ended{no_result}` and a reminder turn 2;
  - stopped mid-turn, the agent's report accepted before the stop: no new turn; the step returns that report;
  - stopped mid-turn, the tab gone: `session.opened{adopted: false}`, a new tab id, `turn.ended{error}` for the old turn, and a full prompt with every earlier result under `## Earlier steps`;
  - the reviewer's later turn in an adopted run shows only what is new to it (prompt-shaping 01 still holds across a resume).
- `test/herdr_adapter_test.rb`: an adopted pane whose foreground is the shell is not alive; a new pane with the same answer still is (the grace is kept for launches).
- **AT-11: an agent tab adopted.** Workflow: AT-7's build and review loop. The harness stops the runner during the reviewer's first turn, and the fake reviewer's script then posts `changes "Name it better."`, which is refused (stale). On resume: `run.started{cause: resume}`, `session.opened{role: reviewer, tab_id: fake-tab-2, adopted: true}`, `turn.ended{no_result}`, a reminder, the reviewer's post, then round 2 as AT-7. One reviewer tab in all.
- AT-1 to AT-10 pass unchanged.

## Done when

A run stopped in the middle of an agent's turn resumes into that agent's tab without sending the prompt again, a lost tab is opened again with the whole history, AT-11 passes, and `rake test` passes.
