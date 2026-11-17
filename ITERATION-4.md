# Iteration 4: a second agent reviews, in a fresh session

Status: built 2026-11-17 (decision A(a)). Written 2026-11-17 after iteration 3 (`288000f`). The real two-`claude` demo is waiting for the owner to trust `tmp/demo/workflow.rb`.

## Goal

The roadmap row (brief §13):

| # | Adds | Seam it proves | Done when |
|---|---|---|---|
| 4 | `review` as a second agent, fresh session | Multiple roles, one log | An AT with two tabs |

After `build` (and `verify`, if the workflow has one), a different agent reviews the work in its own tab. It starts a fresh process with no memory of the build conversation. Both agents write to the same run log, and the authority rule keeps each one to its own step.

## What a workflow looks like

```ruby
agent :dev,      launch: "claude"
agent :reviewer, launch: "claude"

workflow :fix do
  step :build,  by: :dev,      prompt: "Implement the request."
  step :review, by: :reviewer, prompt: "Review the change for correctness."
end
```

The hello-world stays at 4 lines. Nothing new is needed in the DSL: `agent` and `step` already accept a second role. The default edges already give review `done → done` and `blocked → run blocked`. Bouncing back to build is iteration 5.

## What already works and what doesn't

Roles are already keyed by name everywhere in the runner:
- `session_for` keeps one tab per role per run.
- The authority rule checks the author's role against the step's `by:`.
- The herdr adapter keeps its status latch and liveness per pane.

So the core loop should need no change. Three things are missing:

1. **The fake adapter is single-session.** `@status`, `@alive`, `@env` and `@cwd` are one global value each. A second launch overwrites the first, so an AT can't tell two tabs apart, and a post from the wrong tab can't be expressed. The fake needs per-handle state. Its script also needs a way to say which role each prompt is for.
2. **The reviewer has no defined way to see the build's work.** See decision A.
3. **No AT, and no herdr smoke test, launches two roles in one run.** In particular, nothing tests that the linked workspace's root shell tab is closed exactly once, by the first role, while the second role's tab still opens in the group.

## Decisions for the owner

### A. How does the reviewer see what build did? (blocking)

Both agents work in the same per-run worktree, so the code is there. What the reviewer lacks is the base to diff against and what the build agent said it did.

- Owner Pick: **(a) Recommended. Base commit and earlier results, in the env and the prompt.** Add `WF_BASE` (the `worktree.created` head sha) to the agent env. The turn prompt gains an `## Earlier steps` section listing each completed step's name, exit and result text (from its `step.reported` blob). This is the smallest version of seam 4 (step inputs) that stays open to named inputs later. It changes `Render.turn`, which is a core change and goes in LEAKS.
- **(b) Nothing new.** The workflow author writes "run `git diff` against the base" into the review prompt. That costs zero core change, but the reviewer has to guess the base and never sees build's summary.
- **(c) Declared inputs now** (`step :review, inputs: [:build]`). This is seam 4 in full, and it builds ahead of the roadmap.

### B. Reviewer exits for now (non-blocking)

Recommendation: keep `done`/`blocked`. "Changes needed" is iteration 5's first typed exit. Until then, a reviewer who finds a problem posts `blocked` and the run ends blocked with the review text as the reason. That's honest, if blunt.

Owner: Agreed

### C. Does the dev tab stay open during review? (non-blocking)

Recommendation: yes. Tabs are left in place at run end today, and iteration 5 bounces back to the same dev session. Closing tabs belongs with delivery cleanup (iteration 8).

Owner: Agreed

### D. The stale `WF_STEP` problem (LEAKS #4): not triggered here

Review is a different role with its own session and its own `WF_STEP`, so iteration 4 does not hit it. It still has to be decided before iteration 5. The recommendation is unchanged: option (a), drop `WF_STEP` and have the write path post for the role's current step.

Owner: Agreed

## The AT

`acceptance/006-review-in-a-second-tab/`, with the workflow above, plus a scripted verify step if we want AT-5's chain intact (I'd leave it out to keep the AT about one thing).

The fake script plays both agents. dev posts `done`, then reviewer posts `done`. Expected events, abridged:

```
workflow.bound, run.started
step.entered      start → build
session.opened    role dev,      tab fake-tab-1
… dev's turn …    step.reported  author agent:<run>/dev
step.entered      build → review
session.opened    role reviewer, tab fake-tab-2      ← a second tab
agent.signaled    reviewer idle
turn.started      reviewer turn 1   (prompt has the Earlier steps section, if A(a))
step.reported     author agent:<run>/reviewer
turn.ended
step.entered      review → done
run.ended         done
```

Expected projection: `sessions` has both `dev` and `reviewer`, with different tab ids.

### Unit tests (not ATs)

- A post from dev's env while review is current is rejected (exit 67) and is invisible in the projection. This is AT-3's rule, applied across roles.
- The reviewer's env has `WF_ROLE=reviewer` and its own `WF_STEP`. With A(a), it also has `WF_BASE`.
- Each role gets its own launch command and cwd (for example, `cwd:` set on the reviewer only).
- herdr unit test: with a group, the root shell tab is closed after the first launch only.
- herdr smoke test: a two-role stub run opens two tabs in one linked workspace.

## Out of scope

- A judged bounce (`judge`), typed exits, round counters: iterations 5 and 6.
- Running agents in parallel. Steps stay strictly sequential.
- Closing or reusing tabs across runs.
- Declared step inputs (`inputs:`). Only A(a)'s fixed "earlier steps" section, if chosen.

## Work order

1. Give the fake adapter per-handle state, and a per-role prompt queue that keeps the old flat `on_prompt` as-is for AT-1 to AT-5. Existing ATs must pass unchanged.
2. Write AT-6 and get it to pass. Ideally only the fake changes.
3. Decision A: implement the chosen option, and log it in LEAKS/DECISIONS.
4. Write the unit tests above, plus the herdr root-tab unit test and the two-role smoke test.
5. Do a real demo in `tmp/demo`, now its own repo: two `claude` tabs in the run's workspace.
6. Update README, DECISIONS and LEAKS. Stop and report.
