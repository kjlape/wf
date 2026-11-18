# Cycle: run lifecycle and housekeeping

Status: done (01 r-aee7; 02, 03, 05 r-d3a9; 04 r-11f7). Written 2026-11-17. Roadmap cycle 2 (`ROADMAP.md`).

## Goal

Small leftovers from dogfooding, each one a fix run. A run is easy to start but leaves a lot behind, and two of the checks that tell a live run from a dead one are weaker than they look:

- **The lock does not name its run.** `Store#live?` says only that some runner holds `<state>/lock`. So `wf answer --run <old>` and an agent's `wf post` from an old tab both pass the "is the run live" check for a run that crashed without a `run.ended`, as long as any newer run is live. They record an answer nobody will read. The views guess the live run as "the newest running run" (`Views.live_run`).
- **New agent steps look like legacy script steps.** The fold accepts a runner `step.reported` in a step without the `script` marker once a `script.started` for it comes before any turn. That keeps pre-marker logs readable, but a new agent step has no marker either, so the gap in LEAKS §17 is still open for new runs.
- **Delivered runs leave their worktree, branch and tabs behind.** On 2026-11-17 that was 15 worktrees (223 MB) and 15 `wf/*` branches, and the tabs of every completed run have been closed by hand.
- **A blocked run stays in the inbox forever.** Nothing marks one as dealt with, and `wf clean` keeps the log the inbox reads. r-aee7 (iteration 01) was refused at deliver because master had moved, and the owner delivered it by hand, but it is still listed.
- **`bin/deliver`'s refusal has never been seen live.** Its tests cover every refusal, but no real run has ended blocked at the delivery gate.

The cycle is complete when:
1. The lock records its run id. `wf answer`, `wf post` and the views know which run is live, and a crashed older run is refused and shown stale, even while a newer run is live.
2. An agent or human step can never take a runner `step.reported` in a run recorded by the new code, including before its first turn.
3. `wf clean` removes the worktree, branch and tabs of ended runs whose work is safe to drop, and leaves everything else alone.
4. One real `wf run fix` has ended blocked at the gate, and `wf clean` has cleaned it up.
5. `wf dismiss <run>` hides a blocked run from the inbox with an owner-signed event in its log, and the log still says why it blocked.

## How the cycle runs

The same rules as `cycles/archive/tui-mvp/00-overview.md`, "How the cycle runs":
- one `wf run fix` per iteration, in order;
- touch only `lib/`, `test/`, `exe/` and the docs, never `workflow.rb` or `bin/`;
- test-first, with a commit per step;
- set the iteration's `Status:` line when it is done;
- record small choices in DECISIONS.

```sh
bin/cycle use run-lifecycle
bin/cycle run next     # one iteration, or:
bin/cycle run all      # every iteration in one unattended run (02 and 04 stop at owner checkpoints)
```

**AT rule:** AT-1 to AT-7 must pass unchanged, except for the change decision A allows in iteration 02. If an iteration finds it needs any other AT change, it stops and runs `wf blocked` (brief rule 4).

## Iterations

| # | Iteration | Delivers |
|---|---|---|
| 01 | [the lock names its run](01-lock-run-id.md) | `Store#live_run`; `wf answer` and `wf post` refuse a run that is not the live one; the views use the lock, not a guess |
| 02 | [agent steps are marked](02-agent-step-marker.md) | `step.entered` says `script: false` for agent and human steps, and the fold never takes a runner report in one. Closes the new-run half of LEAKS §17. **Needs decision A first.** |
| 03 | [`wf clean`](03-clean.md) | Removes ended runs' worktrees, branches and tabs when their work is on the base branch; `--dry-run`, and `--force <run>` for one that is not |
| 04 | [a live refusal at the gate](04-live-refusal.md) | A real run whose change touches `bin/` ends blocked at `bin/deliver`, then `wf clean --force` drops it. A dogfood check, not a code change |
| 05 | [`wf dismiss`](05-dismiss.md) | An owner-signed `run.dismissed` in a blocked run's log; the inbox and the TUI drop the run, and `wf show` says when it was dismissed. Decision D is non-blocking |

Iterations 01 and 03 are independent of 02, so run 01 while you decide A.

## Decisions for the owner

### A. How agent steps are marked (blocking for 02)

Every assertion on events in the ATs compares payloads exactly, and agent steps' `step.entered` has no field today that a script step lacks (`exits` is recorded only when it differs from the default). So marking new agent steps changes an event in every AT: AT-1 to AT-7 each pin at least one agent or human `step.entered` (AT-7 pins 6).

- **A1 (recommended): an explicit `script: false`** on every agent and human `step.entered`. The fold's rule becomes: `script: true` takes a runner report, `script: false` never does, and a missing key is a log recorded before the marker, which keeps the legacy rule. The AT change is mechanical: one `script: false` line under each agent or human `step.entered` in those ATs' `expected_events.yml`, plus a line in each `NOTES.md`. That is how AT-5 gained `script: true` (r-777d).
- **A2: no event change, gate on the runner version.** Bump `Wf::VERSION` to 0.2.0, and apply the legacy rule only in runs whose `run.started.runner_version` is older. The ATs already drop `runner_version`, so they pass unchanged. But the fold's behavior then depends on a version string, and every later format change has to keep that table right.

Owner: A1 (run r-d3a9's checkpoint).

### B. Should a run close its own tabs when it ends? (non-blocking)

Recommendation: no, not in this cycle. A finished run's panes are often worth reading (the reviewer's reasoning, a failed command). `wf clean` closes them when it cleans the run, which is the point where you have decided the run is finished with. Revisit it once `wf show` can show what an agent's pane showed.

Owner: not answered. Shipped as recommended: runs leave their tabs open, and `wf clean` closes them (03, r-d3a9).

### C. What `wf clean` counts as safe to drop (non-blocking)

Recommendation: an ended run (`done`, `blocked` or `interrupted`) whose worktree has no uncommitted changes and whose branch head is already in the run's recorded base branch (`git merge-base --is-ancestor`). Nothing that is only on the run's branch is lost. Anything else needs `--force <run>`, one run at a time. A running or stale run is never touched, even with `--force`. The run's log and blobs are always kept, so `wf show` still works.

Owner: not answered. Shipped as recommended (03, r-d3a9).
