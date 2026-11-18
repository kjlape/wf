# Cycle: parallel runs

Status: done (01, 02 2026-11-17; 03 r-2455, merged by hand at e2366b4; 04 r-5308, r-2130). Written 2026-11-17. Roadmap cycle 3 (`ROADMAP.md`).

## Goal

Several live runs in one state directory. Today runs are serial: the brief's rule 6 says "a lock on the state directory refuses a second live run", so a cycle and a quick fix, or two independent iterations, wait on each other. Setting `WF_STATE_DIR` per run gets around the lock, but the inbox and the TUI read one directory, so the second run's questions are hidden. And the second delivery always blocks: `bin/deliver` refuses with "master has moved since the run started".

What stands in the way today:

- **One lock for the directory.** `Store#with_run_lock` takes `<state>/lock` with `LOCK_NB` and raises `Locked` if it is held. `Store#live_run` reads one run id out of that file. Cycle 2's "the lock names its run" made liveness a per-run question (`not_live_reason(run)`), but the answer still comes from one file.
- **Run ids are not claimed.** `Runner#new_run_id` checks that `runs/<id>/events.jsonl` does not exist yet. That check is safe only because the lock is exclusive. Two runners at once can pick the same id.
- **"The" live run.** `Views.live_run`, `Clean` and `Actions::Dismiss` each ask for one live run. `wf answer` without `--run` answers `store.latest_run`, which is the wrong run whenever the newest run is not the one waiting.
- **Delivery assumes nothing else delivered.** `bin/deliver` refuses a run whose base is no longer master's head. With two runs, the second one is always behind. Two deliveries at the same moment would also race on the main checkout's index (`merge --ff-only` from both).

The cycle is complete when:
1. Two `wf run` in one state directory both start, each holds its own lock, they never share a run id, and every check that asks "is run X live?" gets the answer for X.
2. `wf answer` with no `--run` answers the one run waiting on the owner, and refuses, naming each run, when several are waiting. The TUI's runs list (`r`, `Views::Runs`) and its `live <n>` show every live run.
3. `bin/deliver` holds a lock while it checks and merges. A run that is behind master is reported as behind, distinct from a refusal, and the dogfood workflows send a behind run back to build to rebase and re-test.
4. Two real `wf run fix` started at once have both been delivered, one of them after a rebase.

## How the cycle runs

The same rules as `cycles/archive/tui-mvp/00-overview.md`, "How the cycle runs":
- one `wf run fix` per iteration, in order;
- touch only `lib/`, `test/`, `exe/` and the docs, never `workflow.rb` or `bin/`, except in 03, which changes the gate and which the owner merges by hand;
- test-first, with a commit per step;
- set the iteration's `Status:` line when it is done;
- record small choices in DECISIONS.

```sh
bin/cycle use parallel-runs
bin/cycle run next     # one iteration, or:
bin/cycle run all      # every iteration in one unattended run (03 and 04 stop at owner checkpoints)
```

Until 01 is delivered, a cycle run still holds the whole directory, so run this cycle by itself.

**AT rule:** AT-1 to AT-7 must pass unchanged. None of them looks at the lock file or starts two runs. If an iteration finds it needs an AT change, it stops and runs `wf blocked` (brief rule 4).

## Iterations

| # | Iteration | Delivers |
|---|---|---|
| 01 | [a lock per run](01-lock-per-run.md) | Each run holds `runs/<run>/lock`, a run id is claimed by creating its directory, `Store#live?(run)` and `#live_runs` replace the single live run, and every caller asks about its own run. Replaces brief rule 6 |
| 02 | [answering among several runs](02-answer-among-runs.md) | `wf answer` with no `--run` picks the one waiting run and refuses when there are several; the TUI's runs list and `live <n>` show every live run |
| 03 | [behind at the gate](03-behind-at-the-gate.md) | `bin/deliver` locks around check and merge and reports `behind:`; `fix`, `gated` and `cycle` send a behind run back to build. **Gate change (B1): the owner merges it by hand** |
| 04 | [two runs, both delivered](04-two-runs-live.md) | Two real `wf run fix` at once, both delivered. A dogfood check, not a code change |

01 must come first. 02 and 03 are independent of each other, so 03 can be built while 02 runs, once 01 is delivered (which is the point of the cycle).

## Decisions for the owner

### A. Where a run's lock lives (non-blocking)

- **A1 (recommended): `runs/<run>/lock`, next to the run's log.** The runner claims an id with `mkdir runs/<id>` (atomic; `EEXIST` means take another id), then takes `flock` on `runs/<id>/lock` before the run's first event. Liveness of run X is "someone holds X's lock". Nothing else to keep in sync, and `wf clean` already keeps `runs/<run>/` because the log is there.
- **A2: one directory of locks, `<state>/locks/<run>`.** Easier to list, but a second place that has to agree with `runs/`.

In both, the old `<state>/lock` is still read: while a runner from before this change holds it, the run it names is live and a new runner refuses to start (so old and new runners never mix). New runners never take it.

Owner: not answered. Shipped as A1, as recommended (01).

### B. How "behind" reaches the workflow's Ruby (decided: B1)

The script contract maps exit codes to three exits: 0 `done`, 2 `escalate`, anything else `failed`. Behind has to be told apart from a refusal ("touches the gate") and from a pinned-script refusal (`wf: not run: ...`, also `escalate`).

- **B1 (recommended): text, not a new code.** `bin/deliver` exits 2 and prints a first line starting `behind: `. `workflow.rb` checks `shipped.exit == :escalate && shipped.text.start_with?("behind: ")`, the way the cycle workflow already reads `pick.text.start_with?("complete")` and the delivered sha. No runner change, and control flow stays in plain Ruby.
- **B2: a new exit code, mapped by the declaration.** `script :deliver, run: "bin/deliver", codes: { 3 => :behind }`, and `exits: [:done, :behind, :escalate, :failed]`. Sturdier than a text prefix, but it grows the DSL and the script contract (lib, docs, a DECISIONS line) for one script.

Owner: B1 (2026-11-17).

### C. The lock `bin/deliver` takes (non-blocking)

Recommendation: `flock(1)` on `<git common dir>/wf-deliver.lock`, which every worktree of the repo shares, held from the first check to the end of the merge, waiting up to 60 seconds and then failing (exit 1). It is in util-linux and on this machine. The cost: `bin/deliver` then needs `flock` on `PATH`, which macOS does not ship. The alternative, a `mkdir` lock, works everywhere but leaves a stale lock behind if `bin/deliver` is killed.

Owner: not answered. Shipped as recommended: `flock(1)` on `<git common dir>/wf-deliver.lock`, 60 seconds, `WF_DELIVER_LOCK_WAIT` (03, r-2455).

### D. Does a behind round count toward the 3-round cap? (non-blocking)

Recommendation: yes. A rebase is a build like any other, and the cap is about rounds without delivery. With two runs that keep overtaking each other, the owner hears about it after three. Not counting it would need a second counter in `workflow.rb`, for a case that should be rare once 01 lets each run finish quickly.

Owner: not answered. Shipped as recommended: a behind round counts toward the cap (03, r-2455).
