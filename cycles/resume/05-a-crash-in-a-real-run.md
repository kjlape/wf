# 05: a crash in a real run

Status: done (wf master ❯ exe/wf run fix "Add a one-line note to README's wf resume section saying when a run is stale." wf: warning: herdr server 0.9.1 is older than the installed client 0.9.5; it is compatible, but restart herdr when convenient wf: worktree /home/kjlape/dev/kjlape/wf/.wf/worktrees/r-09cf (branch wf/r-09cf from HEAD) wf: run r-09cf started: workflow fix wf: step build wf: dev launched in tab r-09cf/dev (w68:t2) wf: step review wf: reviewer launched in tab r-09cf/reviewer (w68:t3) ^Cwf: run r-09cf ended error (interrupted) wf master ❯ exe/wf resume r-09cf run r-09cf ended error; only a stale run can be resumed).

## Goal

A real run that loses its runner is finished by resuming it, with real herdr tabs and a real agent. The tests stop runners politely, but here the owner kills the process. 01 to 04 are proven on the fake adapter. This check proves them where the herdr adapter's liveness check (overview risk 1) and a real Claude session decide.

## The run

```sh
wf run fix "Add a one-line note to README's wf resume section saying when a run is stale."
```

## Checks, by the owner

1. While dev is building (its tab busy), kill the runner: `kill -9 <pid>` (the `run.started` pid, `wf events <run>`). The TUI shows the run `stale` within a poll.
2. Resume it from the TUI (Enter, `y`). The dev tab is adopted, not opened again (`wf events <run>`: `session.opened{adopted: true}`), and dev is not sent the prompt a second time.
3. When the reviewer's turn starts, kill the runner again, wait for the reviewer to finish and go idle, then resume from a shell with `exe/wf resume <run>`. The reviewer is reminded once, posts again, and the run goes on.
4. The run is delivered (`bin/deliver`), and `wf show <run>` says `resumed 2×`.
5. Note anything that surprised you, and any shell you needed, in this file's `Status:` line.

## Done when

A real run killed twice is resumed twice and delivered, and the note is in the `Status:` line.
