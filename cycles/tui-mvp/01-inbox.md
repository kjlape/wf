# 01: the inbox view, and `wf inbox`

Status: done (r-dae2).

## Goal

The TUI's main screen, as a pure function plus a plain-text command that prints it. Iteration 05 renders the same view, so nothing here is thrown away.

## Behavior

**`Wf::Views::Inbox.build(store, owner_key_id:, now:)`** returns one entry per run in the state directory that needs the owner, newest first. It reads events and blobs through the store and checks signatures through `Signatures.project`, as `wf status` does. It takes the time as an argument and never reads a clock.

| Kind | When | Fields |
|---|---|---|
| `waiting` | The run is live, a turn is open, and the turn's role is a bound human (`principal.bound`) | run, step, question (the open turn's prompt blob), offered exits, waiting time (from `turn.started.ts`), `own` (the bound key matches `owner_key_id`) |
| `blocked` | The run ended `blocked` | run, step, reason (`exit_escalate`, `no_result`, …), the last result text |
| `stale` | The projection says running, but no runner holds the lock (`store.live?`) | run, step, the time of the last event |

Runs that ended `done`, and live runs with no human turn open, are not listed. A `waiting` entry whose `own` is false is shown, but marked read-only.

**`wf inbox`** prints one block per entry:

```
waiting  r-3f2a  approve  (4m)  Deliver it, or send it back with changes?
         answer: wf answer --run r-3f2a approve|changes "<text>"
blocked  r-777e  deliver  exit_escalate
         not delivered: the change touches the delivery gate, which only the owner merges: bin/test
stale    r-41aa  build    last event 2h ago (no runner holds the lock)
```

It cuts the question and the result text to their first line, plus `…` when more follows. It exits 1 when anything is listed, and 0 with `nothing needs you` when nothing is. That way a script or a status line can poll it. With no owner key, it still lists everything, and it marks every waiting entry read-only.

## Tests

- `Views::Inbox.build`, with hand-written logs: one human turn open (own key), one bound to another key, one blocked by `exit_escalate` with `bin/deliver`'s text, one stale (running, no lock), and one done (not listed). Plus the order (newest first).
- `wf inbox`: the output for that store, the exit codes 1 and 0, and the no-key case.

## Done when

`wf inbox` in the main checkout lists the real runs in `.wf/`, and `rake test` passes.
