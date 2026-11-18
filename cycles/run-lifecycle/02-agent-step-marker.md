# 02: agent steps are marked

Status: not started. Needs the owner's decision A in `00-overview.md` before it runs.

## Goal

In a run recorded by the new code, only a script step can take a runner `step.reported`. An agent or human step cannot, not even in the window before its first turn opens. That closes the part of LEAKS §17's open gap that matters for live runs. Logs recorded before the `script: true` marker (before a6246d3) keep projecting as they did.

## Behavior (written for decision A1; see A2 below)

- **The runner marks every step it enters for a collaborator.** `Runner#enter` records `script: true` for a script step, as now, and `script: false` for an agent or human step. The final `step.entered` into `done` has no collaborator and gets no `script` key.
- **The fold's rule** for a runner `step.reported` (`lib/wf/projection.rb`):
  - `script: true`: accepted while no turn is open, as now.
  - `script: false`: never accepted. It is recorded as an anomaly: `runner step.reported in step <name>, which is not a script step; ignored`.
  - No `script` key: a log from before the marker. The legacy rule stays, so the report is accepted once a runner `script.started` for the step comes before any turn.
- **The AT change (decision A1):** add `script: false` to the payload of every agent and human `step.entered` in the ATs' `expected_events.yml` (all seven: 13 events in total, 6 of them in AT-7). Say so in each AT's `NOTES.md`, as AT-5's does for `script: true`. Nothing else in any AT changes. If anything else would have to, stop and run `wf blocked`.
- **Docs:** LEAKS §17 says the gap is closed for runs recorded since this change, and still open for pre-marker logs, which only matter if someone replays an old run.

**If the owner picks A2 instead:** leave `step.entered` and the ATs alone. Bump `Wf::VERSION` to 0.2.0, and apply the legacy rule only when the run's first `run.started` has a `runner_version` older than 0.2.0 or none. A runner report in an unmarked step of a 0.2.0 run is an anomaly. Write down in DECISIONS that the fold reads the version for this one rule.

## Tests

- Projection, with hand-written logs:
  - A forged runner `step.reported` for an agent step marked `script: false`, preceded by a forged `script.started` and appended before the first `turn.started`, is ignored and recorded as an anomaly. The step's report stays nil.
  - The same forgery in a step with no `script` key is still accepted (the legacy rule, unchanged).
  - A `script: true` step takes the runner's report, as now.
- Runner: an agent step's and a human step's `step.entered` carry `script: false`; a script step's carries `script: true`; `done`'s carries neither.
- Every run under `.wf/runs/` on this machine still projects with no new anomalies. Check it once by hand and say so in the result. It is not a test.
- AT-1 to AT-7 pass, with only the change decision A allows.

## Done when

The forgery above is ignored in a new-format log, old logs project as before, and `rake test` passes.
