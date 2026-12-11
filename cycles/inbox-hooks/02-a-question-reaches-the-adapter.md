# 02: a question reaches the adapter

Status: done (2026-12-10). `rake test`: 1282 runs, 0 failures (1269 before, with a UTF-8 locale). Choices made while building are under "Decisions (made while building)" below; the owner's answer to the first of them was built as 02b (1314 runs, 0 failures).

- **Depends on:** 01. **Parallel with:** 06, 08 (wave 1). **Lane:** A.
- **Size:** M, est ~195 LOC (bottom-up ~130 × 1.5: `Hooks::Call` ~45, `Hooks::State` ~40, the forward phase of `Hooks::Pass` ~35, `wf hooks poll` ~10; analogue: daemon 05's spawner and registry). **Axis:** workflow step (forwarding). If bottom-up passes 140 once written, split: forwarding here, failure recording as 02b.
- **Files:** new `lib/wf/hooks/call.rb`, new `lib/wf/hooks/state.rb`, new `lib/wf/hooks/pass.rb`, `lib/wf/hooks/command.rb` (`poll`), `lib/wf/hooks.rb` (requires), README (its subsection). Tests: new `test/hooks_forward_test.rb`, new `test/hooks_state_test.rb`.
- **Decided before this slice starts** (overview P2, P3, P4, P5).

**Job:** When an agent asks the owner a question in any project on this machine, the owner can run `wf hooks poll` and the question reaches every configured hook exactly once, observed via the fake adapter's request log and the hook's state file (and, with 06 or 08, the remote item).

## Goal

The outbound half of the pitch, and the bookkeeping every later core slice uses.

## Behavior

- **`Hooks::Call.call(hook, verb, body, env:, timeout: 60)`**: spawns the resolved adapter with no arguments, writes `{protocol: 1, verb, hook: {name, settings}, **body}` to stdin, reads stdout; returns the parsed object, or raises `Hooks::Failed` with a one-line reason (not found, exit status plus stderr's last line, not JSON, `{error}`, timeout: the process group is killed). Its env is wf's own, unchanged.
- **`Hooks::State`** (P4): `$XDG_STATE_HOME/wf/hooks/<name>.json`; `State.with(name, env) { |state| ... }` holds the flock on `<name>.lock` and writes atomically on block exit. This slice's fields: `items: {key => {root, ref, url, forwarded_at}}`, `last_poll`, `error`, `failing_since`.
- **`Hooks::Pass.new(hook, env:, clock:, key:)`#run`**, the forward phase: for every root in `Stores.machine`, every `Views.asked_of_owner` entry whose `bound_key_id` is the owner key's, with key `<run>:<seq>@<project>` (P3); one not in `items` is sent with `forward` and `question: {key, project, run, seq, workflow, step, role, text, options, asked_at}`; the returned `ref`/`url` is stored. A failure stops the pass for this hook, sets `error` and `failing_since` (kept from the first failure), and is raised to the caller; a successful pass clears them and sets `last_poll`. An adapter's per-question `{error}` for one item (e.g. no repository for that project, open item O1) is not the hook failing: the question is noted in the state's `not_forwarded`, tried again next pass, and does not stop other questions (02b).
- **`wf hooks poll`**: loads the owner key (none: the usual `wf owner init` refusal, exit 64), runs one pass per configured hook, prints `github  forwarded 1` / `github  forwarded 1; not forwarded: no repo for acme/storefront` / `github  failing: <reason>` per hook; exit 0 when none is failing, 1 otherwise.
- No question of an owner step, a blocked, stale or paused run is forwarded (they are not in `asked_of_owner`; pitch No Gos).

## Tests

- `test/hooks_forward_test.rb` (fake adapter, two project roots): one open question forwarded with every field; a second pass forwards nothing; a question in a second project forwarded with its own key; an answered or closed question not forwarded; a failing adapter (exit 3, not JSON, a crash, a timeout with a short limit) sets `error`/`failing_since` and `wf hooks poll` exits 1 naming it; recovery clears them; a question's `{error}` is `not forwarded: <reason>` with exit 0, kept in `not_forwarded`, retried next pass, and cleared once it forwards or ends.
- `test/hooks_state_test.rb`: atomic write, concurrent `with` blocks serialize (two threads), a missing file reads empty.

## Done when

With the fake adapter configured, `wf hooks poll` after an agent's `wf ask` logs exactly one `forward` request with the question's key, text and options, a second `wf hooks poll` logs none, the hook's state file maps the key to the returned ref, a failing adapter makes `wf hooks poll` exit 1 with its reason, and `rake test` passes.

## Decisions (made while building)

- **Owner decision (built as 02b): a question's `{error}` is not the hook failing.** When an adapter answers `{error}` for one question in `forward` (O1's `no repo for acme/storefront`), the pass forwards the others, runs to its end, sets `last_poll` and clears `error`/`failing_since` as any pass that ends does; `wf hooks poll` prints `github  forwarded 1; not forwarded: no repo for acme/storefront` and exits 0. Several reasons are each printed once, joined with `, ` (`not forwarded: no repo for alpha, no repo for beta`). "Failing" (`error`, `failing_since`, exit 1, slice 10's back-off, 11's and 12's failing state) is kept for a hook that cannot run: adapter not found, non-zero exit or crash, not JSON, a timeout, or `{error}` for a `poll` or `close` (03, 05), all of which raise `Failed` and stop the pass.
- **`not_forwarded` (state file, 02b):** `{key => reason}` for each open question the adapter refused in the last forward phase that finished; absent when empty. Each finished forward phase replaces it whole, so an entry clears once its question forwards or ends (or its run is no longer live); a pass stopped by `Failed` leaves the previous one. Nothing marks a refused question as sent, so each pass asks the adapter again. `Pass#not_forwarded` is this pass's reasons, each once.
- **Size:** 281 lines added, 7 removed in `lib/` (about 190 without comments and blank lines) against ~195 estimated (bottom-up ~130). Past the slice's 140 split point by bottom-up, under ~200 code lines; kept as one slice because "Done when" needs the failing exit and the parts are tested together.
- **Failure reasons** (`Hooks::Failed`, one line): `adapter <cmd> not found`; `exit <n>: <stderr's last non-empty line>` (`exit <n>` alone with no stderr; `signal <n>` if killed); `not JSON: <first line of stdout, 80 chars>` (also for JSON that is not an object); `no result in <timeout>s` (`Hooks::TimedOut < Failed`), after TERM to the process group, then KILL 2s later. One deadline covers writing the request, waiting and reading the output (a review finding): a child left holding stdout, or a request over a pipe's 64 KB that the adapter does not read, used to block without limit. `{error}` raises `Hooks::Refused < Failed` with its text's first line, so the forward phase catches one question's refusal (`not_forwarded`, above) and a poll or close (03, 05), by not rescuing it, treats it as the hook failing.
- **The adapter's environment** is wf's env hash exactly (`unsetenv_others: true`, as the daemon's spawner does), so tests' env is all the adapter sees.
- **State:** `State.with(name, env)` writes when its block returns, and whenever the block calls `State#save` (a pass does after each thing it does, 10); a block that raises writes nothing more. A failed call is recorded inside the block, so items forwarded earlier in that pass are kept. A missing or unparsable file reads empty. `State.read` reads without the lock (for 11). Health is `failed!(reason, at)` (keeps `failing_since`), `ok!` (clears both) and `polled!(at)`; `last_poll` is set when a pass runs to its end, including one in which a question was refused, and not when a call failed.
- **The key's project** is the root's label in `Stores.machine` (its name, or `name#2` for a second root with that name; `Stores#label_of`, new), so `<run>@<project>` from a key is what `wf reply --run` accepts. A question already in `items` under another key with the same root and `<run>:<seq>` is not forwarded again, should a new root renumber the labels. 03 and 05 should find a question's store by the item's `root`, not by the label.
- **`workflow`** comes from the run's projection (`Views::Asked` has none); the views are unchanged.
- **`wf hooks poll`** checks the owner key first (exit 64, `wf reply`'s message), then the config; with no hooks it prints `wf hooks`' two no-hooks lines and exits 0. Columns are padded to the widest hook name. The CLI passes its clock to `Hooks::Command`.
- **For 03 and 05:** add a phase as a private method (or a file) and one call after `forward` in `Pass#run`; raise `Failed` to stop the pass. `@call.call(verb, body)` sends a request with the hook and timeout filled in; let its `Refused` propagate (a refused poll or close is the hook failing). `Pass#forwarded` and `Pass#not_forwarded` are what `wf hooks poll` prints; add readers beside them for more.
- **One bad item does not wedge a hook** (a review finding; changes "stops the pass" above and under Behavior): a failed call is kept as the pass's failure and the pass goes on through its other questions, the poll and the closes. At its end the hook is failing with the first failure's reason, and `Pass#run` raises it as before. After a call times out, its verb is tried no more in that pass, as each try may cost 60s; `not_forwarded` then stays as it was. Only an error wf did not foresee stops the pass where it is.
- **A run's log that can't be read** costs only that run: its question is not forwarded, and shows as the adapter's refusals do (`not forwarded: cannot read run r-3f2a: <why>` in `wf hooks poll` and the daemon log, the run's line in `wf hooks`), not as the hook failing. Only live runs' logs are read. A question's text that is not UTF-8 is sent with its bad bytes replaced.

## Deployment

Not applicable: a local CLI change; nothing runs unless the owner runs `wf hooks poll`. The state file is removed with `rm -r $XDG_STATE_HOME/wf/hooks` (README says so); a lost one is rebuilt by the adapters' embedded keys.
