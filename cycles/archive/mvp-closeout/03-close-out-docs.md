# 03: close out the MVP's docs

Status: done (the done checks name their evidence; both pitches complete; the decoupling cycles archived, and this one left for the owner to archive after the run, since bin/cycle pick reads cycles/mvp-closeout until the run ends).

## Goal

Record what the MVP's real runs showed, and close roadmap cycles 1 and 2. Docs only. In everything this iteration writes, name no client, other project, machine or person (`AGENTS.md`): "a small Qt app", "a client Rails app", "a third project".

## Behavior

- **`cycles/archive/decoupling-onboard/00-overview.md`:** the done-check table gets the real results.
  - A small Qt app (not the one first onboarded) delivered three `fix` runs by fast-forward, with pi reviewing.
  - The client Rails app delivered PRs with passing CI, and follow-up runs on PRs addressed review feedback; the doc already describes them.
  - A third project was onboarded and ran twice.
  - This repository ran from the installed wf: this cycle's own run (its id).
  - Its `Status:` line says done, with those numbers.
- **`cycles/archive/decoupling-core/00-overview.md`:** the one open check (the installed wf runs this repository's `fix` from outside this checkout) is met by this cycle's run; its `Status:` says done.
- **`pitches/decoupling.md`:** `status: complete`, with `completed:` set.
- **`pitches/hardening-and-promotion.md`:** done check 2 is reworded as the owner decided (2026-12-05): it is met by `fix` runs r-8910 and r-8b8d, in each of which the pre-check approved reviews itself and handed one to the reviewer, with `wf show` naming who decided each. It says why a cycle run can't meet the old wording: every iteration changes its own `Status:` line, which the pre-check always hands to the reviewer. Set `status: complete` and `completed:`.
- **Archive both decoupling cycles and this one** under `cycles/archive/`, add them to `cycles/archive/README.md`, and fix links to them.
- **`ROADMAP.md`:** cycles 1 and 2 move from Next to the Done table, each with what it delivered in one row, and Next is renumbered (the daemon becomes 1). The MVP section says the MVP is done, and when.

## Done when

The done checks of both cycles name their evidence, both pitches say complete, the cycles are archived, ROADMAP's Done table has cycles 1 and 2, and nothing checked in names a client, project, machine or person.
