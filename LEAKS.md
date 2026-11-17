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

# Iteration 2

## 7. The projection's public shape gains `worktree`, only when a run has one

- **What I needed:** `to_h` includes `worktree: {path, branch, head}` for runs that have one. A projection should show where its agents work, and `wf status` prints it.
- **Why the brief did not cover it:** §6.4's shape predates worktrees. Adding the key unconditionally would have changed AT-1 to AT-3's expected projections, which need owner agreement.
- **Cost later:** the shape is conditional, so a consumer must treat `worktree` as optional. If worktrees become the default, make the key unconditional (`nil` without one) and update AT-1 to AT-3 with the owner.

## 8. The adapter interface grew `group` and `launch(group:)`

- **What I needed:** a way to place a run's tabs in the herdr workspace opened around its worktree.
- **Why the brief did not cover it:** §10 lists `group` as optional, with no signature.
- **Cost later:** low. `group:` defaults to nil, and adapters without `:group` ignore it. A tmux adapter could map a group to a session.

## 9. The AT harness changed how it compares (no AT file changed)

- **What I needed:** a real git repo in every AT, `TESTDIR` scrubbing inside paths, a general `ANY` sentinel, and an on-disk worktree check.
- **Why the brief did not cover it:** §11.1's normalization had no paths below the test dir and no git.
- **Cost later:** none expected. These loosen nothing: `ANY` still requires a non-null value, and the only previous use (`digest`) behaves as before. AT-1 to AT-3 pass unchanged. They now also run inside a git repo, which they never observe.

## 10. The runner checks the agent's cwd exists before launching

- **What I needed:** a check in `session_for`, plus a matching check in the herdr adapter. The owner's first worktree run started Claude in `$HOME`, because herdr silently replaces a missing `--cwd`.
- **Why the brief did not cover it:** §10's `launch(cwd:)` assumes the multiplexer honours the cwd or fails.
- **Cost later:** none. Every future adapter should do the same post-launch check if its multiplexer can fall back silently (not yet verified for tmux).

# Iteration 3

## 11. The authority rule accepts a runner-authored `step.reported`

- **What I needed:** the projection accepts `step.reported` from the runner when it names the current step of a live run and nothing was accepted since that step was entered. A script step's result is observed by the runner (the exit code), not posted by an agent. Seam 1 asks for "the same event contract", so the script step ends on the same event.
- **Why the brief did not cover it:** §6.3 defines acceptance only for agent-authored reports.
- **Cost later:** low. A guard or `requires:` reads `step.reported` regardless of who ran the step, which is what R1→R4 promotion needs. If promotion ATs (iteration 9) want to tell who decided, the author already says it (`runner` vs `agent:…`).

## 12. Step gains `run`; executor dispatch gains `:script`

- **What I needed:** `Step#run`, and `Executors::Script` behind the existing `executor_for` seam. The runner exposes `workspace`, `pins`, `scripts`, `launch_context`, `resolve_value` and `script_env` to executors.
- **Why the brief did not cover it:** this is the seam it planned. Noted only because `Step` is a core struct.
- **Cost later:** none. `fallback:` (R3) will be another option on the same step, plus an edge from `escalate` to an agent.

# Iteration 4

## 13. `Render.turn` gains an `## Earlier steps` section, and the agent env gains `WF_BASE` (decision A(a))

- **What I needed:** a reviewer launched as a fresh process has no way to see what build did. The owner chose A(a). `Render.turn(request:, step:, earlier:, base:)` now renders, between the request and the task, each completed step's name, exit and result text, oldest first. Text over 2000 characters is cut, and the prompt then gives the blob's path for the full text. When the run has a worktree, the section also names the base commit, and the agent env carries `WF_BASE` (the `worktree.created` head). The section is omitted when no step has completed yet, so a first step's prompt is unchanged.
- **Why the brief did not cover it:** §9.4's template has only the request, the task and the contract. Seam 4 (step inputs) is a later iteration.
- **Cost later:** low. The history comes from the log, never from runner memory. A new internal projection field, `completed` (item 14), lists the accepted `step.reported` of each step the run has left. Declared `inputs:` can later filter that same list, or deliver it as files, without changing the event shape. Script steps' results show up too, so a reviewer sees `verify`'s test output.

## 14. Projection state carries `completed` (bookkeeping only)

- **What I needed:** on a runner `step.entered` whose `from` is the step of the current accepted report, the projection appends that report (`step`, `exit`, `text_ref`, `id`) to `completed`. Like item 3's fields, `to_h` leaves it out, so no AT's expected projection changed.
- **Why the brief did not cover it:** §6.4 has no history, because one step needed none.
- **Cost later:** none expected. Iteration 5's bounce appends a second `build` entry, which is what a re-entered build should see.

## Still open from iteration 1

- Item 4, the stale `WF_STEP` on session reuse, is unchanged. Iteration 4 does not trigger it, because review is a different role with its own session and its own `WF_STEP`. The owner agreed with option (a) (decision D), to be built in iteration 5.
