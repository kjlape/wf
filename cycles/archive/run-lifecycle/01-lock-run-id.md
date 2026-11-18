# 01: the lock names its run

Status: done (r-aee7).

## Goal

Whoever asks "is this run live?" gets the answer for that run, not for the state directory. A run that crashed without a `run.ended` is refused and shown stale, even while a newer run holds the lock.

## Behavior

- **The lock file records the run.** `Store#with_run_lock` already writes `<pid>\n` into `<state>/lock` when it takes the lock. The runner adds its run id as soon as it has one (`Runner#start`, where `@run = new_run_id` is set) and before it appends the run's first event, so the file reads `<pid> <run>\n`. Add a small `Store` method for that, for example `claim(run)`, which is valid only while the lock is held.
- **`Store#live_run`** returns the run id in the lock file while some process holds the lock, and nil otherwise. If the lock is held but the file has no run id yet (between taking the lock and the claim, or a runner from before this change), it returns nil. Callers treat that as "not this run". `Store#live?` stays, for callers that ask only about the directory.
- **The write paths check the run.** `wf post` (`WritePath`) and `wf answer` (`Actions::Answer`, used by the TUI too) refuse unless `store.live_run == run`:
  - With no live runner: `wf: the run is not live (no runner holds <lock>).`, as today.
  - With another run live: `wf: run <run> is not live (the runner holds <other>).`
  - In both cases the result is the same refusal code as today (`BAD_STATE`), and nothing is recorded.
- **The views use it.** `Views.live_run` returns `store.live_run` when that run is running in its log, and drops the "newest running run" guess. `Views::Run#live?` reads the same answer. A running run that is not the live one is `stale` in the inbox, `wf show`, `wf runs` and the TUI, exactly as now.

## Tests

- Store: inside `with_run_lock` and after `claim("r-1")`, `live_run` is `"r-1"`, from the same process and from a second `Store` on the same root. Before the claim it is nil. After the block it is nil.
- The crash case, with fake logs: run A has an open owner turn and no `run.ended`, and run B holds the lock.
  - `wf answer --run A approve` is refused with the "the runner holds B" message, and A's log is unchanged.
  - The same for an agent `wf post` with `WF_RUN=A`.
  - The inbox shows A as stale and B as running.
- The live path still works: a run answering its own open owner step through `wf answer`, and an agent's `wf done` in the live run, are recorded (the existing tests cover this; keep them passing).
- AT-1 to AT-7 pass unchanged.

## Done when

A crashed older run cannot take a `wf answer` or a `wf post` while a newer run is live, the views agree on which run is live, and `rake test` passes.
