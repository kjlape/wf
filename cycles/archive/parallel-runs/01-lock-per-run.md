# 01: a lock per run

Status: done (2026-11-17). Decision A: A1, as recommended.

## Goal

Two `wf run` in one state directory both start and run to the end, side by side. Each run holds its own lock, two runners never take the same run id, and every caller that asks "is run X live?" gets the answer for X. This replaces the brief's rule 6 ("runs are serial").

Decision A says where the lock lives. This slice is written for A1 (`runs/<run>/lock`). If the owner picks A2, only the path changes.

## Behavior

- **Claiming a run.** `Store#claim_run(ids)` replaces `with_run_lock` and `claim`. It tries ids from `ids.next` up to 10 times. For each one it creates `runs/<id>/` with `Dir.mkdir`, where `EEXIST` means the id is taken, so it tries the next one. It then takes `flock(LOCK_EX | LOCK_NB)` on `runs/<id>/lock` and writes `<pid> <id>\n` into it. It yields the id and holds the lock for the block. After 10 tries it raises `Store::Error`, "could not generate an unused run id", as `Runner#new_run_id` does today. `.gitignore` is still written on first use.
- **The runner takes its id from the claim.** `CLI#run` claims the run and passes the id to the runner, so `Runner#start` no longer generates one. The id is still claimed before the run's first event. `Runner#new_run_id` and the existence check on `events.jsonl` go away.
- **Liveness is per run.**
  - `Store#live?(run)` is true while some process holds `runs/<run>/lock`.
  - `Store#live_runs` lists every run whose lock is held, sorted.
  - `Store#not_live_reason(run)` keeps its callers and its codes, with one message change: with no runner holding that run, it says `run <run> is not live (no runner holds its lock)`. The message for "the runner holds <other>" goes away, because another run being live no longer says anything about this one.
  - `Store#live_run` and the no-argument `Store#live?` go away. Their callers move to the per-run question: `Views.live_run` becomes `Views.live_runs`, a set, and `Views::Runs`, `Views::Inbox`, `Views::Run`, `CLI#status`, `Clean` and `Actions::Dismiss` each ask about the run in front of them.
- **The old directory lock.** A runner from before this change holds `<state>/lock` and names its run in it. While some process holds that file, the run it names counts as live (`live?` and `live_runs` include it), and `claim_run` refuses with today's `Locked` message, so an old runner and a new one never run at once. New runners never take it. A `<state>/lock` that no one holds is ignored and left in place.
- **`wf clean` and the views** behave as today for each run. A running log whose lock no one holds is `stale`, in every view. Two live runs are both `running`.
- **Git.** Two runs in one repo each add their own worktree and branch (`wf/<run>`). If `git worktree add` fails because another git process holds a lock (`index.lock`, or a ref lock), `Git.add_worktree` retries up to 3 times, 200 ms apart, before raising as today. Add the retry only if the two-run test below shows that failure. Record in DECISIONS which it was.
- **Docs.** The README's description of the state directory and its lock, a DECISIONS line saying rule 6 is replaced, and a LEAKS entry for the new lock files.

## Tests

- Store:
  - Inside `claim_run`, `live?(id)` is true from the same `Store` and from a second `Store` on the same root. After the block it is false, and the lock file is left behind.
  - Two nested `claim_run` calls on the same root (two `Store`s) both succeed, with different ids, and `live_runs` lists both.
  - With `SequenceIds.new(%w[r-1 r-1 r-2])` and `runs/r-1/` already present, the claim gets `r-2`. With 10 taken ids, it raises "could not generate an unused run id".
  - A `runs/<id>/` created between the existence check and the `mkdir` is the `EEXIST` case. Test it by creating the directory from the ids stub before returning the id.
- The old lock: with a process holding `<state>/lock` that names `r-old`, `live?("r-old")` is true, `live_runs` includes it, and `claim_run` raises `Locked`. With the file present and unheld, `claim_run` succeeds.
- Liveness by run, with fake logs:
  - Runs A and B are both running and both hold their locks. The inbox, the TUI's runs list, `wf show` and `wf status` show both as running, and neither is stale.
  - A running log with no lock held is stale, and a `wf answer --run` or a `wf post` with `WF_RUN` set to it is refused with the new message, recording nothing.
  - `wf answer --run A` and an agent's `wf post` in A are recorded while B is live.
- Two runs end to end with the fake adapter, in a temporary git repo with `worktree`. Start two `Runner`s in two threads on one state directory. Both end `done`, with distinct ids, worktrees and branches, and each log holds only its own run's events.
- `wf clean` with one live and one ended run cleans only the ended one.
- AT-1 to AT-7 pass unchanged.

## Done when

Two runs share a state directory and both finish, every view and write path asks about its own run, the brief's rule 6 is recorded as replaced, and `rake test` passes.
