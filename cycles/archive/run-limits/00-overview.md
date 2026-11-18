# Cycle: run limits and `halt`

Status: complete (r-84fa, r-30e9, r-4b41). Written 2026-11-17. Roadmap cycle 1 (`ROADMAP.md`).

## Goal

No run loops forever. The `fix` workflow has no owner in it, so a reviewer that keeps answering `changes`, or tests that keep failing, makes dev rebuild with no end. Each round costs a full agent turn. This cycle gives workflows two things:

- **Workflow authors can stop a run themselves:** `halt "<why>"` ends the run blocked from plain Ruby, and `entries(:build)` says how many times this run has entered a step, so the Ruby can count rounds.
- **The gem has a safety net:** by default, a run that would enter the same step more than `max_step_entries` times ends blocked, even if the workflow's Ruby never checks.

That keeps to the direction: a small primitive (`halt`), a read of the log (`entries`), and plain Ruby for everything else. The default cap covers workflows that forget.

The cycle is complete when:
1. `halt` ends a run `blocked` with the author's message, and the inbox, `wf show` and the TUI display that message.
2. `entries(:name)` returns the count from the log, including the entry that is current.
3. A run that would enter one step more than `max_step_entries` times (default 5) ends `blocked`, reason `step_limit`, before the extra entry is recorded. `limits max_step_entries:` changes the cap or turns it off.
4. The dogfood `workflow.rb` caps its rounds explicitly (owner checkpoint).

## How the cycle runs

The same rules as `cycles/archive/tui-mvp/00-overview.md`, "How the cycle runs":
- one `wf run fix` per iteration, in order;
- touch only `lib/`, `test/`, `exe/` and the docs, never `workflow.rb` or `bin/`;
- test-first, with a commit per step;
- set the iteration's `Status:` line when it is done;
- record small choices in DECISIONS.

```sh
exe/wf run fix "Build cycles/archive/run-limits/<NN-name>.md. Read cycles/archive/run-limits/00-overview.md first."
```

**AT rule:** AT-1 to AT-7 must pass unchanged. None of them enters a step more than twice, so a default cap of 5 cannot trigger in them. If an iteration finds it needs an AT change, it stops and runs `wf blocked` (brief rule 4).

## Iterations

| # | Iteration | Delivers |
|---|---|---|
| 01 | [halt](01-halt.md) | `halt "<why>"`, recorded as `run.ended{cause: blocked, reason: halted, message}`, and shown everywhere |
| 02 | [entries](02-entries.md) | `entries(:step)`, counted from the log |
| 03 | [step cap](03-step-cap.md) | `max_step_entries` (default 5): the default safety net, reason `step_limit` |

## Owner checkpoint: after 02, by hand (this is a gate change). Done 2026-11-17.

Cap the dogfood loop explicitly in `workflow.rb`, so the reason a run stopped is written by the workflow and not left to the default:

```ruby
build_until_delivered = proc do |gated|
  loop do
    halt "#{entries(:build)} rounds without delivery; over to the owner" if entries(:build) >= 3
    step :build, by: :dev, prompt: "Implement the request. Commit your work on the run's branch."
    # … unchanged …
```

It allows 3 rounds: the check runs before `step :build`, so it sees 0, 1, then 2 earlier entries, and halts at the start of a 4th round. `wf trust` the new digest.

## Decisions for the owner

### A. The default cap (non-blocking)

Recommendation: `max_step_entries: 5`, on by default. It is generous enough that no healthy run hits it (the longest so far, r-777d, entered `build` twice), and low enough to stop a runaway in about 5 agent turns. `limits max_step_entries: nil` turns it off.

Owner:

### B. A wall-clock cap (non-blocking)

The brief says a busy agent is never timed out (§9.2). Recommendation: no wall-clock cap in this cycle. If one comes later, check it only at step boundaries, never in the middle of a turn, so the owner never loses work in progress.

Owner:

### C. `step.entered.round` (non-blocking)

Every `step.entered` records `round: 0`. It would be natural to record `entries - 1` there, but that changes AT-6 and AT-7's expected events, and brief rule 4 needs the owner's agreement for that. Recommendation: leave `round` alone in this cycle, because `entries` reads the count from the log anyway. Revisit it with promotion tests (roadmap 9).

Owner:
