# Cycle: decoupling, part 2 (three real projects)

Status: done (the real runs: a small Qt app, three `fix` runs by fast-forward with pi reviewing; the client Rails app, PRs with passing CI and follow-up runs on PRs; a third project, onboarded and run twice; this repository from the installed wf, r-6a60). Written 2026-11-28. Roadmap cycle 2, part 2 (`pitches/decoupling.md`, "Part 2"). Built on branch `decoupling-onboard`. Each workflow was written by following `wf skill` (wf-onboard), with the owner answering its questions.

## Goal

The installed wf delivers real work on a small personal app, on a mature client Rails repository, and on this repository, each through its own workflow and scripts, with core growing only where a workflow proves it must.

## The owner's answers (wf-onboard, step 2)

| Question | The game (`~/src/game`) | the client app (`acme/storefront`) |
|---|---|---|
| Where the workflow lives | in its repository: `workflow.rb`, `bin/smoke`, `bin/deliver` (commit 1899696, not pushed) | external: `~/dev/client-workflows/acme/storefront/` (its own git repository, listed in `~/.config/wf/config.toml`) |
| How work ships | fast-forward `master` in the main checkout | push `wf/<run>`, open a PR against `main`, wait for its checks; PRs on the client's GitHub are allowed |
| Who builds and reviews | `claude --model sonnet` builds, `pi` reviews | `claude --model sonnet` builds, `claude --model opus` reviews (as this repository) |
| What the owner approves | a change to `workflow.rb`, `bin/smoke` or `bin/deliver` (bin/deliver refuses it; the owner merges by hand) | nothing before the PR: wf's review decides whether to open it, the client's reviewers decide the merge |
| What counts as verified | `bin/smoke`: build from clean with no warnings, the core tests, and `build/game` up 6s in a headless sway, closing cleanly | `bin/verify`: the specs for the files the branch changed, plus the migration-needs-schema rule; CI runs the full suite |

The game is the "new Qt app" of the pitch, by the owner's choice. It is SDL3 and CMake, not Qt. It needs a Vulkan GPU, so `QT_QPA_PLATFORM`/`SDL_VIDEO_DRIVER=offscreen` can't present, and the smoke test starts it under a headless sway instead.

## Iterations

| # | Iteration | Delivers | Status |
|---|---|---|---|
| 01 | the game's workflow | `fix`: build (claude), review (pi), `bin/smoke`, `bin/deliver` (fast-forward, refuses its own gate files, `behind:` back to build), 3 rounds, blocked steps to the owner | done; scripts checked from a fresh worktree, the loop under fake agents (send-back, behind, gate refusal, cap) |
| 02 | the client app's `fix` | `bin/setup` (the owner's worktree hook for ports and the cluster name; images `app-wf-<svc>:<content hash>` built with the `the client's local` buildx builder, which reaches the proxy registry; postgres, gems, JS and CSS, test databases as CI loads them), `bin/verify`, `bin/deliver-pr` (push, PR whose body lists each step, who decided it and its outcome, and verify's output), `bin/checks` (failures, with the 60 log lines before each failed job's first error, go back to build), `bin/teardown` after delivery and before every halt | done; setup, verify, teardown and delivery's refusals checked on a real worktree of `origin/main`; `bin/checks` against PR #4440's real failure; the loop under fake agents |
| 03 | the client app's `feedback` | `wf run feedback --input pr=<n> "..."`: base worked out from the PR (open, not from a fork; fetched; `origin/<head>`), `bin/pr-comments` (unresolved threads, review summaries, conversation) shown to the first build, the same loop, and `bin/push-pr` (never forced; `behind:` when the PR moved) | done; `bin/pr-comments` against PRs #4443 and #4370; the loop under fake agents |
| 03b | the client app's `update` (added after the real runs, at the owner's request) | `wf run update --input pr=<n> "..."`: `bin/merge-base` merges `origin/<the PR's base>` into the PR's head as GitHub's "Update branch" does (a merge, never a rebase); up to date ends the run; a clean merge goes straight to setup, verify and `bin/push-pr` with no agent turns; a conflict (merge aborted, files named), failing specs or failing checks go to the build loop. The loop gained `verify_first:` and `catch_up:` (rebase for `fix` and `feedback`, merge for `update`) | built (client-workflows 74a142b); the loop under fake agents (clean, up to date, conflicts, verify failing after a clean merge), `bin/merge-base` against a local origin (clean, up to date, conflict) and against #4481 (up to date). No real run yet: #4479 and #4481 were already up to date |
| 03c | the client app's `persona-iteration` (added after the real runs, at the owner's request; a temporary adapter) | `wf run persona-iteration --input unit=<ID> "<ID>"` builds a unit planned by personas (`$PERSONAS_STATE/units/<ID>/item.md`) through the fix loop. `bin/persona-unit` refuses a unit that isn't queued, is locked by persona-run, depends on an unfinished unit, or continues a feature branch already on origin; otherwise it notes the run in `next:` and prints the item, which every build and review is shown. `prompts/persona.rb` (Ruby, so trust covers it) translates personas' environment for the builder (`./run`, the stack, ports, owner writes) and has review approve against Done when. A plan that walks the app gets `bin/demo-env` before the first build; the build's turn is sized by grade (nit 1h, 1-day 3h, 3-day 6h); the PR is described by the unit's Goal, Why and Done when. `bin/persona-writeback` records the end in item.md (shipped: done, branch, shas, ended, "owner: set outcome"; halted: still queued, why in `next:`). The loop gained `context:`, `how_more:`, `review_more:`, `build_timeout:`, `app_first:`, `given:` and `finish:` | built (client-workflows ed524a3); the loop under fake agents (ship and write back, the unit shown to build and review, a refused unit, a walk starting the app first, a halt writing back), both scripts against a scratch personas state (15 checks), `bin/persona-unit` against a copy of the real state (I05 read as 1-day with a walk, I04 refused as done). Fixed after reading unit I07 (7fecf8f): `feature: main` was refused as earlier work (in personas it means a PR into main; the PR setting is in the project's project.md); a unit running `./run rails ...` now gets the development app before build too; the build prompt maps the plan's `agent/<ID>-<n>` branch to `wf/<run>`; the review prompt undoes what the build created before rerunning a state-dependent Done when check. First real run: I07 (r-b9af, 2026-11-30), PR #4485 with every check passing, no owner help |
| 04 | a core fix the workflows needed | `DSL.load` evaluated the workflow with string `instance_eval`, so the loader's locals (`project`, `source`, `path`, `digest`, a helper's `key`...) shadowed the DSL: with no project passed, `project` was nil | done (f7a9d36) |
| 05 | real runs | the done check below | the owner's |

## Done check (pitch, Part 2)

| Check | Where it stands |
|---|---|
| a small Qt app, onboarded with the skill, delivers a real change by fast-forward with a non-`claude` reviewer | met by a second small Qt app (not the game this cycle first onboarded): three `fix` runs delivered by fast-forward, with pi reviewing. The game's workflow was checked as in 01 above |
| the client app, onboarded with the skill, delivers a real change by a PR with passing CI, nothing from wf committed to it | met: PRs with passing CI (the runs below; #4485 is the first from request to green with no owner help); `git status` in the client app shows nothing from wf |
| a follow-up run on that PR addresses real review feedback and pushes onto it; its checks pass again | met: `wf run feedback --input pr=<n>` addressed real review on a PR (r-8e7f on #4479, and follow-up runs on other PRs), and checks passed again (see "Found in the client app's first real runs") |
| this repository's runs work unchanged from the installed wf | met: cycle mvp-closeout ran as one `wf run cycle` from the installed wf (r-6a60) |
| a third project is onboarded and runs | met: a third project was onboarded with the skill and ran twice |
| DECISIONS lists every core change Part 2 needed and the workflow that needed it | 04, in DECISIONS under this cycle |
| the cycle leaves a list of what the workflows share | below |

## What the workflows share (for the plugins cycle, roadmap 7)

Seen in at least two of wf's own, the game's and the client app's workflows:
- **The build loop**: build → review → verify → deliver, capped at 3 rounds, with `sent_back` choosing what the next build is shown, `blocked` going to an owner `unblock` step (retry or stop), and `behind:` going back to build to rebase. All three copy it nearly line for line.
- **Fast-forward delivery** with a lock, a clean-worktree check, `behind:`, and a refusal for changes to the files that decide delivery (wf, the game).
- **Waiting on a PR's checks** and returning failures as a send-back (the client app's `fix` and `feedback` share `bin/checks`).
- **Setup and teardown around a run**: a per-run environment started by the first step and stopped after delivery and before every halt. `stop = ->(why) { step :teardown ...; halt why }` is the pattern.
- **A per-run base from an input** (`feedback`'s and `update`'s PR head), with fetching in the base callable.
- **Entering the loop somewhere other than build**: `feedback` shows the first build the PR's comments, `update` verifies and delivers before any build. The loop takes `first:` and `verify_first:` for it; a plugin version would need the same.
- **Shaping the loop per workflow**: by `persona-iteration`, the client app's loop takes eleven options (what every step is shown, extra prompt text for build and review, the build's turn, starting the app first, extra delivery input, a hook when the run ends). A plugin loop would need the same seams; the option count says where it's heading.

## Found in the client app's first real runs (2026-11-30)

Run r-8a71 (`fix`, #3550) built, reviewed and verified, then delivery refused it. Fixed in client-workflows, not core:
- setup's `db:migrate` re-dumps `db/schema.rb` from the cluster's postgres 16.2, which writes check constraints differently from the committed file, so the worktree was dirty at delivery. Setup now puts back each schema file the migrate changed (7e8b773).
- a dirty worktree at delivery halted the run; it now goes back to build as `uncommitted:` (b8289d2).
- deliver-pr pushed whatever branch the worktree was on, and `main` has no branch protection: it now pushes only `wf/$WF_RUN`; push-pr refuses a PR headed by main, master, the default branch or its own base (6ab0d4d).
- deliver-pr's PR body had an empty "Local verify" block, and its steps table showed each step's output ref where the exit belonged: it parsed `wf show`'s text, whose step lines now end `at <sha>`. The client's reviewer caught it. Fixed by dropping that column (c85d693); the bodies of #4479, #4480 and #4481 were rewritten by hand, since runs pin their scripts at start.

The halted run's work was delivered by hand as PR #4479 (`bin/deliver-pr` fed the run's request). The client reviewer's review (two missed sites) and the owner's (bind values, not interpolation, in SQL) then went through `wf run feedback --input pr=4479` (r-8e7f), which built, reviewed, verified and pushed onto the PR, then halted on two faults in `bin/checks`, both fixed (7806348):
- 9s after the push it reported the previous commit's checks, already finished and failed, because GitHub had not yet moved the PR's head. It now waits for the PR's head to be the pushed commit and for that commit's checks to register.
- push-pr printed "pushed ..." before "checks failed:", so the workflow's `start_with?("checks failed:")` route back to build missed and the run halted. Delivery now prints checks' verdict first.
- it missed again in r-9a44 (#4481): `git push 2>&1` put GitHub's "remote: Create a pull request" lines first. Push output now stays off stdout unless the push fails (24a22c6).

#4479's CI failures were neither from its change, and each became its own `fix` run, the first to go from request to PR with no hand-holding:
- a date time bomb: a spec dates its record 2026-10-27 and expects "N days ago", which became "about 1 month ago" around 2026-11-26, on every branch. PR #4480 (r-1845).
- a flaky spec: a spec keeps a Tempfile's path but drops the Tempfile, which GC can unlink between two loads (ENOENT). PR #4481 (r-9a44).

What these say about wf, beyond the client app's scripts:
- a workflow's routing by a script's first line is brittle: a status line printed before the verdict silently turns a send-back into a halt. A script's verdict could be its own field rather than its text's first line.
- scripts that parse `wf show`'s human output break when the output changes. A stable, machine-readable way to read a run's steps and a step's output (`wf show --json`, or the step results in the script's stdin) would have avoided it.
- a fix to a workflow's scripts doesn't reach runs already started (pinned at run start, by design), so their deliveries repeat the bug.
- an ended run can't be retried from a step, so r-8a71's finished work needed the hand-delivery above.
- bringing a PR up to date with its base had no wf way: `feedback` halts on a PR with no comments, and spends a build and a review on what git does alone. The `update` workflow (03b) does it in the workflow, with no core change.
- moving work planned by personas into wf needed an adapter (03c), because wf has no work items of its own. It is the stopgap for roadmap cycle 5's ledger, and what it had to carry is a first list of that ledger's needs: a unit's state, lock, dependencies, grade (to size the build's turn), acceptance criteria shown to review, and the end of a run written back (state, branch, shas, ended, outcome asked of the owner). It can't hold personas' unit lock for the whole run, so persona-run on the same unit at once is only warned against, in `next:`. And the command names the unit twice (`--input unit=I05 "I05"`), more evidence for the owner's note on verbose commands.
- the first real `persona-iteration` run, unit I07 (r-b9af), went from item.md to PR #4485 with CI passing and no owner help, in about 15 minutes (10 of them CI). The development app came up before build because the plan runs `./run rails`. The builder followed the plan's Stop if rules and fixed the course lookup and rubocop gaps the reshaped unit still had, within its Scope cuts, without asking. The reviewer reset the records the build had made (students, registrations, schedules) and reran every Done when check itself before approving. Triage said `note` (a development-only seed), so the PR carries a "What changes for users" table and no video. Writeback set I07 done with its branch, shas and dates, and asked the owner for the outcome. Seen in the PR body: the steps table shows `internal_check ... escalate`, which reads as trouble but means "may change behaviour", and the long step name breaks the column.
- a shaped unit meets a run's real environment only in the run, and that's by design: the builder raises what the plan didn't foresee, and the owner answers through wf. I07 as first shaped looked semesters up by exact title, which a freshly seeded database (what a run uses) doesn't have; reshaped, it still has gaps (the seed's course lookup, a rubocop rule its own output breaks) that the run is expected to raise. Replaying a unit's plan before the build would do the builder's work for it (the owner, 2026-11-30). What the run needs instead is for the builder to ask rather than stop: a step reported `blocked` costs a round, and an owner's stop ends the run, whose work is then a pain to rescue (as r-8a71's was). `persona-iteration`'s build prompt now sends a "Stop if" to `wf ask` and keeps `wf blocked` for when the owner says stop (client-workflows 3890c23). In core, rescuing an ended run's work (retrying it from a step) is the gap that makes `blocked` costly.

**The owner's note: the commands are too verbose.** They work when an LLM types them out, but they are not a good UX for managing runs by hand. Seen in these runs:
- `wf trust <64 hex digest>` (`wf where` prints it; the TUI's `t` is the short way).
- `wf run feedback --input pr=4479 "<a paragraph>"`: an input that is the workflow's whole point is a flag, and the request carries scope that could default.
- delivering a halted run's finished work: `cd <state>/worktrees/r-8a71 && git checkout -- db/schema.rb && wf show r-8a71 <request ref> | jq -Rs '{request: .}' | WF_RUN=r-8a71 WF_BASE_BRANCH=main <workflows repo>/.../bin/deliver-pr`. Only stale runs resume; an ended run has no "retry from this step".
- every command needs the project's directory, and runs are named by generated ids.

## Gaps found (not fixed in core: no workflow was blocked)

- *Closed by cycle mvp-closeout 01: a workflow declares `cleanup :script`, which the runner runs on every ending and `wf clean` runs for a run whose runner never did.* A run that ends any other way than a halt the workflow wrote (killed, crashed, `agent_unseen`) leaves its the client app cluster up. `wf clean` removes the worktree, but runs no workflow script, so the cluster outlives it; `docker compose -p app-wf--<run> down -v` by hand. The pitch named this as the likeliest core change; a workflow-declared clean-up script is the candidate.
- herdr reports its `claude` integration as outdated (v10 < v11) on this machine. Runs have worked with it; `herdr integration` updates it.
