# 04: two runs, both delivered

Status: done (r-5308, r-2130). r-5308 delivered at 75b8b17; r-2130 was told `behind: master moved to 75b8b17`, rebased cleanly and delivered at 08b699a. Surprise: the first README request named a `wf runs` paragraph and command that do not exist, so dev blocked it (r-6c98, dismissed) and it was rerun against the TUI runs-list sentence. The `live 2` top line was not watched: an unrelated cycle run (r-40a8) was live at the same time.

## Goal

See the cycle work for real: two `wf run fix` started at once in the same checkout and state directory both reach master, and the one that finishes second is sent back to rebase instead of ending blocked.

## The runs

Two deliberately trivial changes to different files, so the rebase is clean. Start them within a few seconds of each other, from the main checkout, in two terminals or herdr tabs:

```sh
exe/wf run fix "In README.md, in the TUI paragraph that ends '`r` lists every run, newest first.', add one sentence after that one saying the list shows every run in the state directory, so two live runs appear as two rows. Change nothing else."
exe/wf run fix "In DECISIONS.md, add a line under this cycle's heading saying that cycle parallel-runs 04 was the first time two runs were delivered side by side. Change nothing else."
```

Keep `wf tui` open in a third tab while they run.

## What to check

- Both runs start. The TUI's runs list (`r`) shows both as `running`, and the TUI's top line says `live 2`.
- The two runs have different ids, worktrees and branches, and each log has only its own events.
- One run delivers first. The other one's deliver step says `behind: master moved to <sha> ...`, and the run goes back to build, not to blocked.
- The second run's next build rebases onto master, goes through review and verify again, and delivers.
- `git log --oneline master` has both changes, and `git rev-parse master` matches the second run's branch head.
- `wf inbox` says `nothing needs you`, and `wf clean` cleans both runs.

## Done when

Every check above held. Write `Status: done (<run>, <run>).`, with a one-line note of anything that surprised you (for example a git lock failure that 01's retry had to absorb, or a run that never became behind because the other finished first: if that happens, run the pair again).
