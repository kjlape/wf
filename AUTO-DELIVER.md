# Proposal: deliver to master automatically on a passing review

Status: implemented 2026-11-17 (`bin/deliver`, `test/deliver_test.rb`, the dogfood `workflow.rb`), taking the recommendations for A, B and C. Not yet exercised in a live run (see Rollout). Written 2026-11-17, with `master` at `a6246d3` (run r-777d merged).

## Why

In r-777d, the first dogfood run with the owner in the loop, the owner's two answers took about 17 of the run's 21 minutes. The machine work (build, tests, review) took about 4. The owner's first answer was a reviewer note pasted back as `changes`, and the second was "ship it". The owner then merged by hand. When the reviewer approves and the tests pass, the owner adds little at the gate, and the merge is mechanical.

This needs **no wf change**. It uses only what is on `master`: plain-Ruby control flow, `exits:` on agent and script steps, and scripts declared at the top of the file. It is the brief's iteration 8 (gated delivery), written as a workflow, with the gate held by the reviewer agent instead of the owner.

## The workflow

```ruby
# wf on wf (dogfooding). Each run gets its own worktree on branch wf/<run>.
# Delivery is automatic: a passing review plus passing tests fast-forward master.
# bin/deliver refuses (and the run ends blocked, for the owner) when it cannot.
worktree
agent :dev,      launch: "claude"
agent :reviewer, launch: "claude"
script :tests,   run: "bin/test"
script :deliver, run: "bin/deliver"

workflow :fix do
  loop do
    step :build, by: :dev, prompt: "Implement the request. Commit your work on the run's branch."
    review = step :review, by: :reviewer, prompt: "Review the change for correctness.",
                           exits: [:approve, :changes]
    next if review.exit == :changes
    tests = step :verify, by: :tests, exits: [:done, :failed]
    break if tests.exit == :done
  end
  step :deliver, by: :deliver
end
```

How it runs:

- **Review asks for changes:** the run goes back to `build` in dev's existing tab. Dev's prompt lists the review under `## Earlier steps`.
- **Tests fail:** the run goes back to `build`, and the test output is listed the same way.
- **Review approves and tests pass:** the run calls `deliver`. Tests run *after* the review, so the commit that is merged is the commit that last passed. The tests also see anything the reviewer committed.
- **`deliver` refuses** (exit 2, `escalate`) **or fails:** the call didn't list those exits, so the run ends `blocked` with `exit_escalate` or `exit_failed`. The script's stdout says why. The branch stays put for the owner.
- **`blocked` from dev or the reviewer** still ends the run, as it does today.

The reviewer's prompt does not need to say how to approve. The rendered contract lists the offered exits (`approve`, `changes`, `blocked`) and the command for each one.

## `bin/deliver`

The script is pinned at run start like `bin/test`, so no agent can change it during the run. It runs in the run's worktree.

```sh
#!/bin/sh
# Delivers a wf run: fast-forwards master in the main checkout to this run's
# branch. Exit 0 delivered, 2 refused (needs the owner), anything else failed.
# stdin is the step's JSON; unused.
set -u
refuse() { echo "not delivered: $*"; exit 2; }

branch=$(git symbolic-ref --quiet --short HEAD) || refuse "the worktree is not on a branch"
[ -z "$(git status --porcelain)" ] ||
  refuse "the worktree has uncommitted changes, so the tested files are not the committed ones"
main=$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")
[ "$(git -C "$main" symbolic-ref --quiet --short HEAD)" = master ] || refuse "$main is not on master"
[ "$(git rev-parse HEAD)" != "$(git rev-parse master)" ] || refuse "nothing to deliver: the branch is master"
git merge-base --is-ancestor master HEAD ||
  refuse "master has moved since the run started; merge or rebase by hand"
gate=$(git diff --name-only master...HEAD -- :/workflow.rb :/bin/)
[ -z "$gate" ] || refuse "the change touches the delivery gate, which only the owner merges: $gate"
git -C "$main" merge --ff-only --quiet "$branch" || exit 1
echo "delivered $branch to master at $(git rev-parse --short HEAD)"
```

Since the gate step (tasks 00, 2026-11-18), a gate refusal also prints the gate diff (cut at 200 lines), and `bin/deliver --gate` skips only the gate refusal; the dogfood workflows run it from the main checkout after the owner answers `merge` at the `gate` step (option A(b) below).

Since parallel-runs 03, `bin/deliver` also holds `flock` on `<git common dir>/wf-deliver.lock` around its checks and the merge, and reports a branch behind `master` as `behind: ...` before the gate check. The script above is the original; `bin/deliver` is the current one.

Every refusal protects against something specific:

| Refusal | Why |
|---|---|
| Uncommitted changes in the worktree | `bin/test` runs on the working tree, so a pass on uncommitted files says nothing about the commit being merged |
| The main checkout is not on `master` | The merge would land on whatever branch the owner happens to have checked out |
| Nothing to deliver | A run that changed nothing should not report a delivery |
| `master` has moved | `--ff-only` refuses this anyway, but saying it up front gives a clearer message. Since parallel-runs 03 this is not a refusal: `bin/deliver` prints `behind: ...` (still exit 2), and the dogfood workflows send the run back to build to rebase |
| **The diff touches `workflow.rb` or `bin/`** | Pinning protects only the current run, and `wf trust` covers only `workflow.rb`, not the scripts it runs (brief §16). Without this rule, an agent could change `bin/deliver` or `bin/test`, its reviewer could approve it, and every later run would trust the change. Changes to the gate itself always go to the owner: the run asks them at the `gate` step, and `merge` runs master's `bin/deliver --gate`. A changed `workflow.rb` would also need re-trusting before the next run (`--gate` prints the `wf trust` line) |

A merge that fails in the main checkout (for example, the owner has local edits to a file the branch changes) exits 1, which is `failed`, and the run ends blocked. Git leaves the main checkout as it was.

## Tests

`test/deliver_test.rb` runs `bin/deliver` against a temp repo with a linked worktree on `wf/<run>`, one case per row above plus the happy path:

- **Happy path:** `master` fast-forwards to the branch head, the exit code is 0, and the main checkout's files are updated.
- **Each refusal:** exit 2, `master` unchanged, and stdout names the reason.
- **A failed merge** (conflicting local edit in the main checkout): exit 1, `master` and the main checkout unchanged.

Implementation note: the first draft matched the gate paths relative to the script's cwd (`-- workflow.rb bin/`). wf runs a script in the repo-relative directory it was invoked from, so a run started from a subdirectory would have delivered a `bin/` change. The gate paths use git's top-of-repo pathspec (`:/bin/`) instead, and a test pins it.

`test/runner_test.rb` also drives the repo's real `workflow.rb` through the fake adapter, with stub scripts: a review that asks for changes, then a test failure, then delivery, run once.

`bin/test` runs `rake test`, so these tests also run inside every dogfood run. Because `bin/deliver` and its test live in `bin/` and `test/`, this proposal is itself a gate change. It goes in through the owner (see Rollout).

## What it records

Each delivery is visible in the log, and nothing is inferred:

- the reviewer's `step.reported{exit: approve}`, authored `agent:<run>/reviewer`, with the review text;
- `script.started` / `script.ended{rc: 0}` for `verify`, then for `deliver`, with `deliver`'s stdout naming the commit;
- `step.entered{to: deliver, trigger: done}`, the recorded decision.

A refusal shows up as `run.ended{cause: blocked, reason: exit_escalate}`, and `deliver`'s stdout says why.

## What the owner gives up, and keeps

- **Gives up:** the reviewer agent is now the only judgment before `master`. The tests and `bin/deliver`'s refusals are the only deterministic checks.
- **Keeps:**
  - every change to the gate (`workflow.rb`, `bin/`);
  - every case `bin/deliver` refuses;
  - `master` moving while a run is out;
  - `wf trust` on any changed `workflow.rb`.

## Options for the owner

### A. Escalations: end the run, or ask the owner? (non-blocking)

- **(a) Recommended. End the run blocked.** The owner reads `deliver`'s stdout and merges by hand. Nothing else is needed, and the run's outcome is unambiguous.
- **(b) Ask the owner in the run.** Keep `human :owner`, and on `escalate`, ask whether to merge anyway:
  ```ruby
  d = step :deliver, by: :deliver, exits: [:done, :escalate]
  if d.exit == :escalate
    ok = step :approve, by: :owner, prompt: d.text, exits: [:approve, :reject]
    step :merge, by: :merge if ok.exit == :approve    # script :merge, run: "bin/deliver --force-gate"
  end
  ```
  That is a second pinned script mode and more Ruby. It is worth it only if escalations turn out to be common.

Owner: (a) first; since 2026-11-18, (b) for gate refusals only: the `gate` step (`exits: [:merge, :stop]`) runs `deliver_gate`, the main checkout's `bin/deliver --gate`. It is not pinned, since it is master's copy rather than the branch's. When the runner refused a changed, pinned `bin/deliver` (`wf: not run:`), the `gate_diff` step first runs the main checkout's `bin/gate-diff`, so the owner's prompt carries the gate diff either way. Both resolve the main checkout from the launch context's `repo_root`, not from `wf run`'s directory. Other refusals still end the run (`fix`, `gated`) or ask `undelivered_N` (`cycle`).

### B. Which branch receives deliveries (non-blocking)

`master` is hard-coded, because this repo has no `main`. A script argument (`run: "bin/deliver master"`) costs nothing once a second repo uses this.

Owner:

### C. Clean up after delivery (non-blocking)

Worktrees and branches are left in place, as they are today. `bin/deliver` could delete the branch after a fast-forward, but the runner still holds the worktree, and a failed run's branch is evidence. Recommendation: no cleanup in this change. Handle it once there are enough leftover `wf/*` branches to be a nuisance.

Owner:

## Rollout

1. **The owner, or a dogfood run that ends at the current owner gate, adds** `bin/deliver`, `test/deliver_test.rb`, and the new `workflow.rb`, then merges them by hand. This change is to the gate, so it cannot deliver itself.
2. `wf trust <new digest>`.
3. **First run:** the owner watches. They check that `deliver`'s stdout names the commit that `master` is now at, and that `git -C <main> status` is clean.
4. **One deliberate refusal:** run a request that touches `bin/`, and confirm the run ends `blocked` with `exit_escalate`.
5. Record both runs in SPIKES.
