# 03: a run mid agent turn moves to the daemon

Status: done (2026-12-10, branch `detach-03`). `rake test`: 1200 runs, 0 failures.

- **Depends on:** 02. **Parallel with:** 04, 05, 06, 07 (wave 2).
- **Size:** S, est ~40 LOC (bottom-up ~25 × 1.5). **Axis:** data variant (what the open step is waiting on: an agent).
- **Files:** `lib/wf/executors/agent.rb` (`watch_turn`: reads the detach flag on every poll).

**Job:** When a terminal run is in an agent's turn (busy, idle, or with an open question) and the owner runs `wf detach`, the agent keeps working in its tab and the daemon adopts the same tab and the same question, observed via `run.detached` with `waiting: "agent"` or `"question"`, the daemon child's `session.opened{adopted: true}` for the same `tab_id`, no new `turn.started`, and the agent's `wf done` accepted by the daemon's runner.

## Goal

The pitch's most common case, "at once" while an agent works. The daemon's side already exists: `Runner#adopt_session` (`lib/wf/runner.rb:525`) takes the recorded tab when the agent is back within `Adapter::RESTORE_GRACE`, and `Executors::Agent#call` with `resume:` watches the open turn without a new prompt (`lib/wf/executors/agent.rb:31`). An open question stays open, and its answer is delivered by whoever holds the run (cycle resume 03).

## Behavior

- `watch_turn` calls `@r.detach_if_asked!(waiting: ...)` on every poll (the flag SIGUSR1 sets, 02; a trap never acts by itself), after the report and alive checks (a report or an exited harness wins). `waiting` is `"question"` while this step's agent has an open, unanswered question, else `"agent"`. An answered but undelivered question is delivered first, as the pause does (`:168`).
- Only inside `watch_turn`. `wait_ready`, the gap between `turn.started` and `send_text`, and `settle` don't check, so a prompt that was recorded is always typed before the runner lets go (00-overview Risks). A signal that arrives there sets the flag, which is acted on at `watch_turn`'s first poll or the next boundary.
- Right after a prompt (or the owner's answer) is typed, the mux may still say idle. The runner holds on until the agent starts on it, for up to 10 s (`PROMPT_GRACE`): the daemon's runner would take that idle agent for one that finished and remind it.
- The adopted tab: `await_agent` treats an agent that is busy or idle as back. Nothing new is needed in the adapters.

## Tests

- `test/detach_handover_test.rb` (02's harness): a busy agent (fake adapter `status: busy`): `run.detached` with `waiting: "agent"`, then the child adopts the tab (same `tab_id`, `adopted: true`), no second `turn.started`. The fake agent then posts its result and the run goes on in the daemon.
- An open question: `waiting: "question"`. The owner answers after the move, and the daemon's runner delivers it (`question.delivered`).

## Done when

`wf detach` on a run mid agent turn, with or without an open question, moves it at once. The daemon adopts the tab with no new prompt, the agent's result is accepted, and `rake test` passes.

## Deployment

Not applicable: same as 02. Rollback: revert; detach then waits for the next boundary instead.
