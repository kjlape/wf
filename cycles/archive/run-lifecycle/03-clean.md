# 03: `wf clean`

Status: done (r-d3a9).

## Goal

One command removes what finished runs leave behind (worktrees, `wf/<run>` branches and herdr tabs) without losing any work, so the owner stops cleaning up by hand.

## Behavior

- **`wf clean [--dry-run]`** looks at every run in the state directory and, for each one, prints one line saying what it did or why it left the run alone.
- **What counts as safe (decision C):** a run is cleaned when all of these hold:
  - it has a `run.ended` (`done`, `blocked` or `interrupted`) and is not the live run (`Store#live_run`, iteration 01);
  - its worktree, if it still exists, has no uncommitted changes (`git status --porcelain` is empty);
  - its branch head is an ancestor of the recorded base branch's current commit (`git merge-base --is-ancestor wf/<run> <base>`), so the work is already on the base branch.

  Everything it needs is in the log: the `worktree.created` event has the path, branch and base. A run without a worktree has nothing to clean, except its tabs.
- **Cleaning a run** does three things:
  - `git worktree remove <path>`, never with `--force`;
  - `git branch -d wf/<run>`, never `-D`;
  - closing every tab its `session.opened` events recorded, through the herdr adapter's `close` (a tab that is already gone is fine).

  It never touches the run's log or blobs, so `wf status`, `wf show` and `wf events` still work for a cleaned run. It writes nothing to the log.
- **Left alone, with the reason printed:**
  - a running or stale run (`running`, or `stale: no run.ended`; even `--force` leaves these);
  - uncommitted changes in the worktree;
  - a branch with commits not on the base branch (print how many);
  - a run already cleaned (no worktree, no branch, no open tabs). Print nothing for this one, so a second `wf clean` is quiet.
- **`wf clean --force <run>`** cleans one named run that is not safe, as long as it has ended: `git worktree remove --force` and `git branch -D`. It prints what it threw away (the branch head's short sha and its commit count past the base), so the owner can recover with `git branch wf/<run> <sha>`.
- **herdr not reachable:** the git part still runs. The line for that run says its tabs were left open, and the exit code is 1.
- **Exit codes:** 0 when everything it tried succeeded (including when nothing needed cleaning), 1 when any removal failed, and 64 for a usage error.
- **Usage text:** add `wf clean [--dry-run] | wf clean --force <run>` to `CLI::USAGE`.

## Tests

Use a temporary git repo, fake logs, and the fake adapter for tabs.
- A delivered run (its branch merged into master by fast-forward) is cleaned: the worktree directory and the branch are gone, and its two tabs were closed. A second `wf clean` prints nothing about it.
- A blocked run with an unmerged commit is left alone, with the count printed. `--force` on it removes the worktree and branch, and prints the sha.
- A worktree with an uncommitted file is left alone, even if its branch is merged.
- The live run and a stale run are never touched, with or without `--force`.
- `--dry-run` prints the same lines and changes nothing (the worktree, the branch and the tabs are all still there).
- herdr failing: the git cleanup happens, the line says the tabs were left open, and the exit code is 1.

## Done when

`wf clean` on this repo's own state directory would clean the delivered runs and keep the rest (check with `--dry-run` and quote the output in the result; do not run it for real), and `rake test` passes.
