# Cycle: close out the MVP

Status: done. Archive it under `cycles/archive/` by hand once this run has ended: `git mv` it, add its row to `cycles/archive/README.md`, and change its Done row in `ROADMAP.md` from `cycles/mvp-closeout/` to `cycles/archive/mvp-closeout/`. Written 2026-12-05. Closes roadmap cycles 1 (hardening and promotion) and 2 (decoupling, the MVP) in `ROADMAP.md`.

## Goal

Finish what the MVP's real runs left open, and close cycles 1 and 2.

The real runs met almost every done check: a small Qt app delivered by fast-forward with a non-`claude` reviewer, and a client Rails app delivered PRs with passing CI, including follow-up runs that addressed review feedback. What's left:
- **A run that ends abnormally leaves its environment up.** A client run that is killed, crashes or ends `agent_unseen` leaves its per-run Docker cluster running. `wf clean` removes the worktree but runs no workflow script. This was the one core change the onboarding found (`cycles/archive/decoupling-onboard/00-overview.md`, "Gaps found").
- **An errored run can't be cleaned.** `wf clean` refuses a run whose `run.ended` cause is `error`, a Ctrl-C included (ROADMAP, "Known bugs"). The fix exists as one commit on branch `fix-clean-error`.
- **The bookkeeping.** The done checks' results are not all recorded, and both cycles are still open.

This cycle runs as one `wf run cycle` in this repository, from the installed wf. That run is itself decoupling's last done check: "this repository's runs work unchanged from the installed wf".

Hardening's done check 2 asked for a cycle run in which the pre-check decides at least one review. A cycle run can't produce one: each iteration sets its own `Status:` line, and the pre-check hands every diff that changes a `Status:` line to the reviewer. The owner decided (2026-12-05) to count two `fix` runs instead: r-8910 and r-8b8d each had reviews the pre-check approved and one it handed to the reviewer, and `wf show` names who decided each. 03 records that.

## How the cycle runs

- one `wf run cycle mvp-closeout`, from the installed wf (`bin/install` first, then `wf trust` the workflow's digest);
- test-first, with a commit per step, and `rake test` passing at every delivery;
- touch only `lib/`, `test/`, `exe/`, `acceptance/`, `skill/` and the docs; never `workflow.rb` or `bin/`;
- the projection stays a pure fold;
- set the iteration's `Status:` line when it is done, and record small choices in DECISIONS, and new event types in LEAKS;
- if a choice belongs to the owner, `wf blocked` with the question rather than guessing;
- name no client, other project, machine or person in anything checked in (`AGENTS.md`).

The `daemon` branch is being built at the same time. 01 changes how a run ends, and so will the daemon, so the daemon branch rebases onto master once 01 is delivered.

```sh
bin/install                    # the installed wf at master
wf where                       # prints the workflow's digest to trust
wf trust <digest>
wf run cycle mvp-closeout      # the installed wf, not bin/cycle run (which runs this checkout's exe/wf)
```

## Iterations

| # | Iteration | Status |
|---|---|---|
| 01 | [A workflow's cleanup script](01-cleanup-script.md) | done |
| 02 | [Clean an errored run](02-clean-an-errored-run.md) | done |
| 03 | [Close out the MVP's docs](03-close-out-docs.md) | done |
