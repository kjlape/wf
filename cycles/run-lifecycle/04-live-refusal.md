# 04: a live refusal at the gate

Status: done (r-11f7). Surprise: the first try (r-fae3) changed bin/test, and the verify step refused the changed pinned script before deliver ever ran, so a change to any pinned script (bin/test, bin/deliver, bin/cycle) stops at its step; only workflow.rb reaches the deliver gate.

## Goal

See `bin/deliver` refuse in a real dogfood run, end to end, the way it will when it matters: the run ends blocked, the inbox says why, master does not move, and the branch is kept for the owner. Then `wf clean --force` (iteration 03) throws the throwaway branch away.

## The run

A deliberately trivial change that touches the gate:

```sh
exe/wf run fix "Add one comment line near the top of bin/test saying it is the tests script step that workflow.rb declares. Change nothing else."
```

## What to check

- The run goes through build, review and verify, then ends `blocked` at `deliver`. The deliver step's result says `not delivered: the change touches the delivery gate, which only the owner merges: bin/test`.
- `wf inbox` lists the run as blocked, with that text.
- `git rev-parse master` is the same before and after.
- The branch `wf/<run>` has the commit.
- `wf clean --dry-run` leaves the run alone (it has 1 commit not on master), and `wf clean --force <run>` removes its worktree and branch, closes its tabs, and prints the sha.

## Done when

Every check above held. Write `Status: done (<run>).`, with a one-line note of anything that surprised you. The run stays in the inbox until 05 lets the owner dismiss it.
