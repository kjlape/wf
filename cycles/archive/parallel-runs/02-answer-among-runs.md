# 02: answering among several runs

Status: done (2026-11-17).

## Goal

With several live runs, the owner can still type `wf answer approve` and be sure which run it went to, or be told to choose. The run list and the TUI show every live run, not only the ones that need the owner.

## Behavior

- **`wf answer` with no `--run`** answers the one run that is waiting on the owner, instead of `store.latest_run`. A run is waiting when it is live and its open turn is an owner turn with no report yet. That is the same test `Actions::Answer` already applies, so put it in one place, for example `Views.waiting_on_owner(store)`, which the inbox's `waiting` entries use too.
  - Exactly one waiting run: the answer goes to it, exactly as with `--run`.
  - None: `wf: no run is waiting on the owner in <state dir>.`, code `BAD_STATE`, nothing recorded.
  - Several: refused with `BAD_STATE`, nothing recorded, with one line per waiting run, newest first, that can be pasted as is:

    ```
    wf: 2 runs are waiting on the owner; name one:
      wf answer --run r-1a2b approve|changes   # approve: Deliver it, or send it back with changes?
      wf answer --run r-3c4d build|again|stop  # checkpoint_2: Build cycles/...
    ```

    The comment is the step name and the first line of its prompt, cut as the inbox cuts it.
  - A run that is waiting but bound to another owner key is not counted. It cannot take this owner's answer anyway, and the inbox already shows it as `read-only`.
- **`wf answer --run <id>`** is unchanged.
- **The TUI** answers the entry the owner selected, through `Actions::Answer` with an explicit run, so it is unchanged. Its top line gains `live <n>` after the state directory when at least one run is live.
- **The TUI's runs list** (`r`, `Views::Runs`; there is no `wf runs` command) marks each live run (`running`) and each stale one as today. Nothing new is needed beyond 01, but add a test with two live runs.
- **README**: the `wf answer` paragraph says how a run is picked with several live.

## Tests

- `wf answer approve` with fake logs:
  - One waiting run among two live runs: the answer is recorded in the waiting run and the other run's log is unchanged.
  - Two waiting runs: the refusal lists both, newest first, and neither log changes.
  - No waiting run, but a newer run that is running or blocked: "no run is waiting", nothing changes. Today this case answers the newest run, or refuses it.
  - One waiting run bound to another key, plus one bound to ours: the answer goes to ours.
- The inbox's `waiting` entries and `wf answer`'s choice come from the same function. Test the function directly, and keep the existing inbox tests passing.
- TUI frame: `live 2` with two live runs, and nothing when no run is live.
- AT-1 to AT-7 pass unchanged.

## Done when

`wf answer` with no `--run` can no longer answer a run the owner did not mean, the TUI shows how many runs are live, and `rake test` passes.
