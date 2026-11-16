# LEAKS

These are changes to the core (store, projection, runner loop, event types) that I needed but the brief did not specify.

## 1. The projection needs the workflow definition

- **What I needed:** `fold(events, definition)` instead of `fold(events)`. The authority rule ("the author's role is the step's `by:` role") and the exit vocabulary live in the definition, not the log. Nothing in the specified payloads says which role performs a step.
- **Why the brief did not cover it:** §6.4 calls the projection a pure function of events. §6.3 requires a check that needs the definition.
- **Cost later:** low. Every reader must load the bound definition first: the runner, `wf post`, `wf status`, and later replays. This is why item 2 exists. It stays pure: the definition is data, and no IO happens.

## 2. The bound workflow source is stored as a blob

- **What I needed:** the runner writes `workflow.rb`'s bytes to `blobs/<digest>` at bind. The write path (a separate process) has to know the current step's exits and role. Re-reading `./workflow.rb` would be wrong, because the agent may have edited it.
- **Why the brief did not cover it:** §8.1 says the CLI dry-runs through the projection, but not where the CLI gets the definition.
- **Cost later:** none. It matches seam 6 (recorded resolution) and lets replays reconstruct the exact definition. One consequence: loading re-checks trust, so the runner and the agent must share the user-level trust dir.

## 3. Projection state carries turn bookkeeping

- **What I needed:** internal fields `turn`, `turn_open` and `report`, beyond the §6.4 shape. These are needed for "a result was already accepted for this turn" and "no turn is open". `to_h` still returns exactly the §6.4 keys.
- **Why the brief did not cover it:** §8.1 lists the check, but §6.4 lists no field to support it.
- **Cost later:** none. Rounds (iteration 6) will extend the same state.

## 4. `WF_STEP` goes stale when a role's session is reused (not fixed; pinned by a test)

- **What I needed:** nothing yet. A single-step workflow never hits this. But "one tab per role per run" (§3.10) and "`WF_STEP` in the agent's env at launch" (§5.4 #14) together mean a second step for the same role posts with the old `WF_STEP`. The write path then refuses it with 67. `test/runner_test.rb` pins this as current behavior.
- **Why the brief did not cover it:** iteration 1 has one step. The two rules conflict only from the second same-role step on, which is iteration 5's judged bounce back to `build`.
- **Cost later:** iteration 5 must pick one of these:
  - (a) Drop `WF_STEP` from the contract, and have the CLI post for whatever step the projection says the role is currently performing.
  - (b) Keep a per-session "current step" file that the runner rewrites on `step.entered`.
  - (c) Open a fresh session per step.

  (a) is the smallest and keeps the projection as the judge.

## 5. Runner loop behavior added around adapter status

- **What I needed:**
  - (i) An `unknown`-for-10 s grace at startup, so harnesses herdr does not recognize can run at all. Without it, `unknown` would always end the run `no_ready`.
  - (ii) `turn.ended{outcome: error}` before a `harness_exited` end.
  - (iii) In the herdr adapter, synthesizing a missed busy edge from `state_change_seq`. I found this live: a fast agent went working→idle between polls and the run hung with no turn bound.
- **Why the brief did not cover it:** §9.2 says to use status as the lifecycle signal, but does not say what `unknown` means at startup, or what to do when an edge is missed between polls.
- **Cost later:** low. (iii) is inside the adapter and keeps the interface unchanged. A stall detector or run cap (planned) would make (iii) less critical.

## 6. Launch is not atomic across herdr calls

- **What I needed:** nothing changed, but I note it here. `adapter.launch` is `tab create` followed by `pane run`. If `pane run` fails, a tab exists with no `session.opened` event. I hit this once while developing and closed the tab by hand.
- **Why the brief did not cover it:** the adapter interface has one `launch` call.
- **Cost later:** recovery or adoption (`adopted: true`) work will want either an event before the command starts, or the adapter closing its own tab on a partial failure.
