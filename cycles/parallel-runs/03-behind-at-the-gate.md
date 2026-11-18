# 03: behind at the gate

Status: not started. Waits on the owner: decision B, and the owner merges it by hand, because it changes `bin/deliver` and `workflow.rb`.

## Goal

When two runs work at once, the second one to finish finds master has moved. Today `bin/deliver` refuses it like any other problem ("merge or rebase by hand"), and the run ends blocked. Instead, wf should say the run is *behind*, and the dogfood workflows should send it back to dev to rebase onto master and go through review and tests again. Two deliveries at the same moment should take turns instead of racing on the main checkout.

This slice is written for decisions B1 (a `behind: ` text prefix on exit 2) and C (`flock(1)`). If the owner picks B2, the workflow checks `shipped.exit == :behind` instead, and the runner and DSL changes for `codes:` come first, test-first, in `lib/`.

## Why the owner merges it

`bin/deliver` refuses any change to `workflow.rb` or `bin/`, and the run pins `bin/deliver` when it starts, so a run that changes it stops at its own deliver step (`wf: not run: bin/deliver ... changed`). Cycle 2's 04 saw both. So the run builds, reviews and tests the change as usual, ends blocked at deliver, and the owner reads the branch, merges it by hand and runs `wf dismiss <run> "merged by hand at <sha>"`.

## Behavior

- **`bin/deliver` takes a lock.** It holds `flock` on `$(git rev-parse --path-format=absolute --git-common-dir)/wf-deliver.lock` from before its first check to the end of the merge, waiting up to 60 seconds (`flock -w 60`). On a timeout it prints `not delivered: another delivery held the lock for 60s` and exits 1, so the step ends `failed`. Every check keeps its order and its words.
- **Behind is its own outcome.** When `master` is not an ancestor of `HEAD`, it prints `behind: master moved to <short sha> since the branch left it; rebase onto master and test again` and exits 2. Every other refusal keeps `not delivered: ...` and exit 2. The gate check stays after the behind check, so a behind run that also touches the gate is reported as behind first, and its rebased version still meets the gate.
- **`fix` and `gated` go back to build.** In `build_until_delivered`, the deliver step moves inside the loop. If the deliver step is behind, the loop goes round again. Dev's next build sees the deliver result under "Earlier steps", rebases the branch onto master, and the new round goes through review and verify (and the owner's approval, in `gated`) before delivering again. Any other result from deliver ends the run as today: `done`, or blocked on `escalate` or `failed`. The 3-round cap counts the rebase round (decision D).
- **`cycle` goes back to build too.** In the deliver loop, a behind result goes back to `build_N` instead of asking the owner (`undelivered_N`). `rounds_N` counts the rebase round. The reviewer's diff can no longer be `since..HEAD`, because after a rebase that range includes the other run's commits on master. It becomes `git diff master...HEAD` (from the merge base), which is only this iteration's commits, rebased or not, because every earlier iteration is already on master. That covers the first iteration too, so `since` and the `$WF_BASE` case go away.
- **The build prompt** (all three workflows) adds one sentence: "If the last delivery said behind, rebase the branch onto master first and resolve any conflicts."
- **Docs**: the `workflow.rb` header comment, and the README's `bin/deliver` and cycle sections.

## Tests

- `test/deliver_test.rb`:
  - master moved: prints `behind: master moved to <sha> ...`, exits 2, and master is unchanged. This replaces `test_refuses_when_master_has_moved`.
  - With the lock held by another process (`flock` in a background `sh`), a delivery waits. With `-w` shortened by an env var for the test, for example `WF_DELIVER_LOCK_WAIT=1`, it fails with the lock message and exit 1, and master is unchanged.
  - Every other existing test passes as it is.
- `test/cycle_workflow_test.rb` with the stub deliver (make its output scriptable per call):
  - `fix`: deliver says behind once, then delivers. The steps are `build review verify deliver build review verify deliver done`.
  - `fix`: behind three times halts at the cap with today's message.
  - `cycle`: behind at `deliver_1` goes back to `build_1`, not to `undelivered_1`, and the iteration then delivers.
  - `cycle`: a `not delivered:` refusal still asks `undelivered_N`.
  - `cycle`: every `review_N` prompt names `git diff master...HEAD`.
- AT-1 to AT-7 pass unchanged (they do not use `workflow.rb`).

## Done when

The run that built this ended blocked at its own deliver step, the owner has merged it by hand and dismissed the run, and `rake test` passes on master. Write `Status: done (<run>), merged by hand at <sha>.`
