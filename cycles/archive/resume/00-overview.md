# Cycle: resume after the runner dies

Status: done (01–04; 05 in part, r-c4ba: adopting a live tab and a resume from the TUI not yet seen for real; Ctrl-C ending a run for good deferred). Written 2026-11-18. Roadmap cycle 7 (`ROADMAP.md`).

## Goal

A run whose runner died carries on from its log instead of starting over. Today a `wf run` process that is killed, crashes, or loses its terminal leaves a run that the inbox calls `stale` (`lib/wf/views/inbox.rb:39`, "no runner holds this run"). Nothing can move it. The agents' tabs may still be open, and they may have finished their work. But `wf done`, `wf ask` and `wf answer` all refuse a run no runner holds (`lib/wf/write_path.rb:83`, `:151`, `lib/wf/actions/answer.rb:57`, `lib/wf/actions/reply.rb:60`). The TUI's Enter on a stale entry only says `see wf show <run>` (`lib/wf/tui/app.rb:167`). The owner's only choice is a new `wf run` with the same request, which loses every result so far. In a cycle run that can be several slices.

Most of what a resume needs is already there, because the runner was built for it:
- Every decision is in the log. `step.entered` is the recorded decision (`lib/wf/runner.rb:309`), each result is a blob, and the resolved `launch`, `cwd` and script commands are recorded (brief seam 6).
- What the runner reads back comes from the log, not its memory: `entries` and the step cap (`lib/wf/run_context.rb:66`, `DECISIONS.md:189`), the earlier results a turn shows (`Runner#earlier_steps`, prompt-shaping 01's A1, "so a resumed run gets the same answer"), and `shows:` refs (`Runner#accepted_report`).
- The workflow block may branch only on step results and the run context (LEAKS §16, decision D of iteration 5). That rule is what makes replaying it sound. It is documented, not enforced.
- The bound source is stored as a blob at bind (LEAKS §2, §15: "nothing reads it now"), and `Loader.load_source` loads bytes under the trust check (`lib/wf/trust.rb:52`).
- `Store#hold_run` takes an existing run's lock (`lib/wf/store.rb:61`). Nothing calls it outside tests yet.
- The brief leaves room for this: `run.started` has `cause: "start"` and `session.opened` has `adopted: false` (brief §6.2).

What the runner keeps only in memory, and a resume has to rebuild from the log: the request (`run.started.request_ref`), the workspace (`worktree.created`, `group.opened`), the script pins (`script.pinned`, never re-pinned, since an agent may have edited the files since), the sessions (`session.opened`), the step being left (`@last`), and the owner key (`principal.bound`).

The cycle is complete when:
1. `wf resume <run>` takes a stale run's lock, appends `run.started{cause: resume}`, runs the bound workflow's Ruby again with each recorded step answered from the log, and goes on live from the step that was open when the runner died. No recorded step runs twice.
2. If the Ruby asks for a different step than the log recorded, the run ends `blocked` with reason `diverged`, naming both steps. It never makes a second history.
3. An agent step that was open picks up its tab when the tab is still there (`session.opened{adopted: true}`), and keeps the turn that was open. An agent that finished while no runner was listening is reminded to post again, and its turn counts as an ordinary reminder. A tab that is gone is opened again, as a new tab.
4. An open script step runs again. An open owner step goes on waiting with no new prompt, and an open `wf ask` question is still delivered.
5. Enter on a stale entry in the TUI offers to resume it, in its own herdr tab, as `n` starts a run.
6. A real dogfood run, killed by the owner in the middle of a step, is resumed and delivered.

## How the cycle runs

The same rules as `cycles/archive/tui-mvp/00-overview.md`, "How the cycle runs":
- one `wf run fix` per iteration, in order;
- touch only `lib/`, `test/`, `exe/`, `acceptance/` and the docs, never `workflow.rb` or `bin/` (05 needs neither);
- test-first, with a commit per step;
- the projection stays a pure fold, and view logic stays pure (`lib/wf/views/`, `lib/wf/tui/app.rb`, `frame.rb`);
- every TUI action goes through the same code as its shell command (`Wf::Actions::*`);
- set the iteration's `Status:` line when it is done, and record small choices in DECISIONS. LEAKS gets an addendum to §6, §16 and §19 where this cycle changes what they say.

```sh
bin/cycle use resume
bin/cycle run next     # one iteration, or:
bin/cycle run all      # every iteration in one unattended run (05 stops at an owner checkpoint)
```

A run of this cycle cannot resume itself if its own runner dies before 01 is delivered. After 01 is on master, `exe/wf resume <run>` works for later iterations' runs, which is the first dogfooding of it.

**AT rule:** AT-1 to AT-9 must pass unchanged. A run that is never resumed writes exactly the events it writes now: no new keys on `run.started`, `session.opened` or `worktree.created` (decision F). If an iteration finds it needs to change one, it stops and asks with `wf ask`. 01 adds AT-10, 02 adds AT-11.

## Iterations

| # | Iteration | Delivers | Size |
|---|---|---|---|
| 01 | [replay to the open step](01-replay-to-the-open-step.md) | `wf resume <run>`: the lock, `run.started{cause: resume}`, the bound source under trust, the runner's state rebuilt from the log, recorded steps answered from the log, `diverged`, and the open step performed when nothing in it had started. Refuses, with no event written, a run whose open step had started. AT-10 | M |
| 02 | [adopt the open turn](02-adopt-the-open-turn.md) | An open agent step: the live tab is adopted (`adopted: true`) and the open turn is watched, not sent again; a gone tab is opened again. AT-11 | M |
| 03 | [open script and owner steps](03-open-script-and-owner-steps.md) | An open script step runs again; an open owner step waits with no new prompt; an open question is delivered after the resume. 01's refusal is gone | S |
| 04 | [resume from the TUI](04-resume-from-the-tui.md) | Enter on a stale entry offers resume, run in its own herdr tab; the stale line in `wf inbox` and the TUI names `wf resume <run>` | S |
| 05 | [a crash in a real run](05-a-crash-in-a-real-run.md) | The owner kills a real `wf run fix` mid-build and mid-review, resumes each, and the change is delivered | owner |

Each needs the one before it. 02 and 03 both change the open step's path in the runner, so they are in sequence, not in parallel.

## Decisions for the owner

### A. Which runs can be resumed (non-blocking)

- **A1 (recommended): only stale runs.** These are runs whose projection says `running` and whose lock no runner holds. A run that ended (`done`, `blocked`, `error`) is not resumed. Its `run.ended` is what the owner and the inbox acted on (a dismissal is accepted only while `blocked`, LEAKS §19). `wf resume` on such a run says why it refuses and writes nothing.
- **A2: also resume blocked runs, as a retry.** It is useful for a `no_result` or `harness_exited` block. But it means appending after `run.ended`, which LEAKS §19 says needs a fresh dismissal rule. That is its own cycle, if dogfooding asks for it.

### B. Which workflow source runs (non-blocking)

- **B1 (recommended): the bound source, the blob that `workflow.bound.digest` names, loaded through `Loader.load_source` under the trust check.** The resumed Ruby is the Ruby that made the log. A `workflow.rb` edited since then, perhaps by the very run being resumed, does not matter. If the bound digest is no longer trusted, `wf resume` refuses with the usual `wf trust <digest>` line. Errors still name `workflow.rb:<line>` (`display:`).
- **B2: the current `workflow.rb`, refused unless its digest matches.** This is stricter, and it blocks the common case: the run being resumed is the one that changed `workflow.rb` in its worktree, and the main checkout has moved on.

### C. What divergence is (non-blocking)

Recommendation: while replaying, the k-th `step` call must match the k-th recorded `step.entered`. That means the same name, the same recorded `exits`, and the same `script` marker. Anything else ends the run `blocked`, reason `diverged`, message `step :<called> at workflow.rb:<line>, but the log entered :<recorded> at #<seq>`. A block that ends, or halts, before the replay reaches the open step has diverged too. No `step.entered` is written while replaying. A `limits` call runs again as Ruby, so it applies as it did.

While replaying, `Runner#projection` folds the log only up to the step being answered. So `entries`, the step cap and `shows:` checks see what they saw the first time. It is one change in one place, rather than one in each reader.

### D. A turn the agent finished while no runner listened (non-blocking)

- **D1 (recommended): the ordinary reminder.** A `wf done` posted while the run was stale was refused, so the log has no report. The adopted agent is idle with nothing accepted, and `watch_turn` already ends that turn `no_result` and sends `Render.reminder`, so the agent posts again. It counts against `no_result_retries` like any reminder. No new code, and the log says what happened.
- **D2: a resume-specific prompt ("wf was restarted; post your result again").** It is clearer to the agent, but it is a second reminder text for one case, and it is not needed: the reminder already says to post.

### E. An open script step (non-blocking)

Recommendation: run it again from the start, with its pins as recorded. A script whose `script.started` has no `script.ended` has written no result, and the dogfood scripts are made to be run again: `bin/test` is read-only, and `bin/deliver` already answers `behind:` when master moved (`bin/deliver:36`). That a second `bin/deliver` on a branch it already merged is a clean no-op is an assumption, not checked. 03 checks it against `bin/deliver` and `test/deliver_test.rb`, and stops to ask if `bin/deliver` is not safe to run twice. The alternative, ending `blocked` (`script_interrupted`) for the owner, is safer for a script with side effects. But it is a block on every crash during tests, which is the most likely place to crash.

### F. Where the resumed runner runs from (non-blocking)

- **F1 (recommended): from the same directory as `wf run`, like every other `wf` command.** The state directory is found from the cwd (`Store.default_root`), so `wf resume` already has to run inside the project. The invocation dir and the repo subdir are taken from there, as `bind` does. When the run has a worktree, `wf resume` checks that the recorded worktree path exists and that its main checkout is this repo (`Git.main_worktree`), and refuses otherwise. The resume line says which subdir it used. No event shape changes, so the AT rule holds.
- **F2: record `invocation_dir` and `subdir` on `run.started`.** It is exact, but it changes AT-1 to AT-9's expected `run.started` payload, which needs the owner's agreement under the brief's AT rule.

### G. Tabs a dead runner left behind (non-blocking)

Recommendation: a tab that is gone is opened again through `session_for`, and the new tab gets every earlier result (`session.opened` resets the role's `last_turn`, prompt-shaping 01). A tab that exists but is not in the log, because it was launched without a `session.opened` (LEAKS §6), is left alone. `wf clean` already reports open tabs. Making launch atomic is not in this cycle.

## Risks

- **The herdr adapter's `alive?` trusts a pane it has not seen running** (`lib/wf/adapters/herdr.rb:143`–`147`: `running || !@seen_running[pane]`). That grace is for a tab whose command is still starting. A resumed runner has a fresh adapter, so an adopted tab whose agent has exited, leaving the shell in front, would look alive. 02 has to check an adopted pane as running from the start (its own `adopt` call, or `alive?` told the pane is not new) and cover it in `test/herdr_adapter_test.rb`.
- **The workflow's Ruby may not be deterministic.** LEAKS §16's rule is not enforced. The divergence check (C) catches a different step name or exits. It does not catch a different prompt. A prompt built from the clock or the filesystem would be different the second time, but the resumed run sends no recorded prompt again (02), so only the open step's next prompt could change. That is acceptable, and DECISIONS says it.
- **Turn numbers and timeouts.** An adopted turn keeps its recorded `turn` number, and its timeout starts again from the resume. A run that is resumed again and again could keep a turn open forever. The step cap and `no_result_retries` still bound the entries and the reminders.
- **The owner's key.** `principal.bound` recorded the key. `wf resume` loads the owner key as `wf run` does, and refuses if its `key_id` is not the recorded one. Signed owner answers verify against the recorded key either way (LEAKS §17).

## Deferred

**Ctrl-C ends a run for good (owner, 2026-11-18: later).** Ctrl-C raises `Interrupt`, and the runner writes `run.ended{cause: error, reason: interrupted}` (`lib/wf/runner.rb`, `conclude`; `DECISIONS.md:20`). So the most natural way to stop a runner makes the run impossible to resume (decision A1). r-09cf hit this in 05. `kill -9` leaves the run stale, and it resumes. The options when this comes back: Ctrl-C leaves the run stale and resumable, which needs a way to end a stale run for good, since `wf dismiss` takes only blocked runs and `wf clean` never touches stale ones; or `wf resume` also takes runs that ended `interrupted`, which appends after `run.ended` (LEAKS §19), and `wf clean` may already have removed their worktree.

## Departures from the draft-slices procedure

This plan follows the repo's cycle format, not the `draft-slices` skill's. There is no `pitches/<slug>.md` and no `slices/` directory here. Cycles are planned from the roadmap row straight into `cycles/<name>/` (as were tui-v2 and prompt-shaping), and `bin/cycle` reads that layout. So the pitch, review and bet preconditions do not apply, and nothing was stamped. There are no merged PRs to calibrate against: work lands on `master` by `bin/deliver`, one commit per step, so there is no PR calibration table and no `est_loc`. Sizes are the roadmap's S/M scale, and 01–06 of tui-v2 in one run (r-2d68) is the nearest guide to what one iteration holds.
