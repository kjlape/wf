---
status: complete
pitched: 2026-11-26
started: 2026-11-26
completed: 2026-12-05
audited: ~
slices: ~
---

# Hardening and promotion: the first rung up the ladder

Roadmap cycle 9. The brief's promise (§1, "The hardening ladder") is that a workflow starts with every decision in a prompt and moves them, one at a time, into scripts, each move a one-line diff and each one checked against what the agent actually decided. wf has been dogfooded for months, and no decision has moved yet.

## Problem

The owner can't harden anything today, for three reasons.

**There is no way to check a candidate script against the past.** The owner might believe "a change that only touches docs doesn't need the reviewer", but nothing tells them how often the reviewer disagreed. The logs hold 61 review verdicts across 36 runs: 54 approve, 4 changes and 3 others. Nothing reads them. The only way to test the idea is to switch the review step over and watch what slips through.

**The logs don't record what code a step saw.** A review's prompt is kept in full, but the commit it reviewed is not. A run's branch is deleted when it is cleaned, and a review that asked for changes reviewed a commit that was later amended or rebased away. So a replay of the past can use only the reviews that approved what was then delivered, because only those commits survive on master.

**There is no middle rung.** A step is either an agent or a script. The owner can't say "let the script decide the cases it's sure about, and hand the rest to the reviewer". That is R3 on the ladder, and it is the safe way to promote anything: the script only ever narrows what the agent sees.

The cost is real but slow. Every run, however small, spends an Opus review turn: slice-status edits, one-line docs fixes, a DECISIONS line. The recorded reviews also show why caution matters. One of the four reviews that asked for changes was on a docs-only diff: r-1866's slice 04 Status line was missing the numbers it promised. A blanket "docs-only means approve" rule would have shipped that miss.

## Appetite

One cycle (S–M). The scope is one agreement report, one fallback rung and one real promotion in the dogfood workflow. There is no general replay of agent turns, no `judge(...)` guard, and no change to how agents are run.

## Solution

### 1. Every step records the code it ran against

From this cycle on, when a step starts and when it reports in a run with a worktree, the log notes the branch's commit. `wf show` prints it next to the step:

```
review_3   approve   at 4c1e9a2   (build_3 at 4c1e9a2)
```

Nothing new is kept for old runs. The report says which recorded entries it could replay and why it skipped the others ("its commit is no longer in the repository").

### 2. `wf agree`: a candidate script against the recorded decisions

```
$ wf agree review bin/review-precheck
replayed 41 of 61 recorded review results (20 skipped: commit gone)

  decided by the script   9   agree 8   disagree 1
  escalated to reviewer  32

disagreements
  r-1866  review_1   reviewer: changes   script: approve
          diff: cycles/prompt-shaping/04-a-cycle-run-that-stays-small.md (1 line)
          reviewer said: "One small change. git diff master...HEAD is a single line: ..."

accepted: none (accept with: wf agree review bin/review-precheck --accept r-1866/review_1 "<why>")
```

- The candidate script gets exactly the input a script step gets, with the step's recorded commit checked out in a scratch worktree. It answers as a script step does: `done` with a verdict, or `escalate` to mean "not mine, ask the agent".
- An agreement only counts when the script decided. An escalation is never a disagreement, because R3 sends those cases to the agent.
- The owner reviews each disagreement. Either they fix the script and run the report again, or they accept it with a one-line reason. Accepted disagreements are kept in the repo next to the script and listed as accepted in later reports. A disagreement that isn't accepted fails the report (non-zero exit), so the report can serve as a test.
- The report never changes a run, and replays with no agent and no herdr.

### 3. `fallback:` lets a script step hand off to an agent

In `workflow.rb`, a script step can name an agent to fall back on (`fallback: :reviewer`).

- The script runs first. When it decides, its verdict is the step's result, and the run goes on as if the agent had said it.
- When it escalates, the same step goes to the agent with the usual prompt plus the script's note on why it escalated. The agent's answer is the step's result.
- `wf show`, the TUI's run view and the inbox say who decided: `review_3 approve (script)` or `review_3 changes (reviewer, after precheck escalated)`.
- Moving the review step from `by: :reviewer` to the pre-check, and back, is a one-line change in `workflow.rb`.

### 4. The first promotion: a review pre-check in the dogfood workflow

`bin/review-precheck` decides only the cases where the past says it's safe, and escalates everything else. Its exact rules come out of the agreement report, which is the point of building the report first. Likely candidates:
- **Escalate:** any change to `lib/`, `exe/`, `workflow.rb` or `bin/`.
- **Send back with `changes`:** an empty diff ("nothing was committed").
- **Approve, or escalate:** a docs-only or `cycles/`-only diff. The r-1866 miss decides which: either accept the disagreement with a reason, or have such a diff escalate when it changes a Status line.

`workflow.rb`'s `fix`, `gated` and `cycle` workflows use the pre-check for review. That's a gate change, so the owner approves it at the gate step and trusts the new digest with `t`.

The cycle is done when:
1. `wf agree review bin/review-precheck` runs over the real logs, and every disagreement is either fixed or accepted with a reason.
2. Real runs with the pre-check show at least one review decided by the script and at least one handed to the reviewer, and `wf show` (and the TUI) say who decided each. *Reworded by the owner, 2026-12-05* (it first said "a real cycle run"): met by two `fix` runs, r-8910 and r-8b8d, in each of which the pre-check approved reviews itself and handed one to the reviewer. A cycle run can't meet the old wording: every iteration of a cycle changes its own `Status:` line, and the pre-check always hands a diff that changes a `Status:` line to the reviewer, so it never decides one.

## Rabbit Holes

- **Re-running agents to compare.** Replaying a recorded agent turn through a new prompt or model looks like the general solution. It isn't. It costs a full agent turn per entry, it's not deterministic, and the brief forbids tuning prompts (§2 rule 1). The report compares a script against what was recorded, never against a fresh agent.
- **Rebuilding old commits.** Old runs' amended or rebased commits might be recoverable from the reflog or from build texts. That works for a few runs and is brittle for the rest. Skip what can't be replayed, and record commits from now on.
- **`judge(...)`, `requires:` and R2.** The brief's other rungs are tempting to build alongside. R3 with `fallback:` is enough for the first promotion, and the others need their own cycle once a real case wants them.
- **A smart pre-check.** Reviewers catch semantic bugs: stale detection per directory rather than per run (r-e482), a resumed run landing in the main checkout (r-d838). No script will. If the rules go beyond the shape of the diff (its paths, its size, whether it's empty), stop: that's the reviewer's job.
- **Making `wf agree` the resume engine.** `wf resume` already replays a workflow's Ruby from its log. The report replays one step's inputs through one script. Sharing code is fine, but don't turn the report into a workflow replay.

## No Gos

- Doesn't replay or re-run agent turns, and opens no herdr tabs when reporting.
- Doesn't promote any decision other than review.
- Doesn't add `judge(...)` guards or `requires:` transitions.
- Doesn't recover the code of steps recorded before this cycle; those entries are listed as skipped.
- Doesn't change what agents are told, beyond passing the pre-check's escalation note to the reviewer.
- Doesn't remove the reviewer from any workflow: every case the script won't decide still reaches the reviewer.
