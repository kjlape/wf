# DECISIONS

These are the choices I made where the brief was silent, one line each.

- Ruby found: 4.0.6 (linuxbrew). The gemspec requires >= 3.2. No gems added. Minitest and rake come from the system.
- Run ids are `r-` plus 4 hex digits. If a generated id is already in use, a new one is drawn (up to 10 tries).
- `.wf/.gitignore` (`*`) is written when the run lock is first taken, so run state never shows up in `git status`.
- The workflow source is stored as a blob whose address is the `workflow.bound` digest. The write path and `wf status` load the bound definition from that blob and never re-read `./workflow.rb`.
- Loading a bound definition re-checks trust. The runner and the agent's `wf done` must therefore see the same user-level trust dir (same `XDG_STATE_HOME`).
- `Projection.fold(events, definition)` takes the definition, because step→role and exits live there (see LEAKS.md).
- Exit 65 is checked against `WF_STEP`'s declared exits. It falls back to the current step's exits when `WF_STEP` is not a step. An absent `exit=` is a 66, not a 65.
- `wf post` parses leading `key=value` words as fields and treats the rest as the text. Text comes from stdin only when stdin is not a TTY. Empty text is a 66.
- "Run not live" (67) means no process holds the `.wf/lock` flock. This is checked by a non-blocking shared flock, which also works from inside the runner process.
- A torn final line in `events.jsonl` is truncated under the append lock before the next append. It was never a committed event.
- Every string field in an event payload must be 4 KB or less. A larger field is refused by `Store#append` with a hint to store it as a `<name>_ref` blob.
- The poll order is: sleep, then status (recording edges), then check the log for an accepted report, then `alive?`, then the idle-edge and timeout checks. The ready wait observes before it sleeps.
- `unknown` status is never recorded as `agent.signaled`. Only `idle`, `busy` and `exit` are signals.
- When the adapter has the `:status` capability, a status that stays `unknown` for 10 s at startup (with the process alive) counts as ready. This makes unrecognized harnesses usable. Without `:status`, the ready wait is skipped.
- When the process is gone mid-turn, the runner appends `agent.signaled exit` and `turn.ended{outcome: error, message: "harness exited"}` before `run.ended{blocked, harness_exited}`.
- A runner exception ends the run with `run.ended{cause: error, reason: <class: message, 300 chars>, rc: 2}`. Ctrl-C ends it with `{cause: error, reason: interrupted, rc: 130}`.
- Callable `launch:`/`cwd:` take zero args or one context (`run`, `role`, `step`, `invocation_dir`). A relative `cwd` is expanded against the invocation dir.
- A later step whose role already has a session reuses that session; there is still one tab per role per run. See LEAKS.md for the stale `WF_STEP` this causes.
- Durations: `2.hours` and `90.minutes` are available by defining `Numeric#second(s)/minute(s)/hour(s)` only when absent. Durations are plain seconds.
- Step names `done` and `blocked` are reserved because they are transition targets.
- `prompt_via: :arg` raises "not implemented" at definition time. `mux :tmux` raises at bind, and `:tmux` accepts only `session:`.
- Each AT's request and workflow name live under a `run:` key in its `script.yml`.
- AT normalization renders the test directory as `TESTDIR` and an expected `digest: ANY` as "any sha256". The harness also fails if script actions are left unplayed.
- `rake test` runs unit tests and ATs. `rake at` runs only the ATs. `rake smoke` runs the herdr smoke test, which is kept out of `rake test` so a plain test run never opens tabs in the owner's herdr.
- Herdr: everything except PATH goes to the pane through `tab create --env`. Shell rc files rebuild PATH, so the adapter types `export PATH='<wf exe>:<runner PATH>'; <command>` with `pane run`.
- Herdr: `send_text` uses `agent prompt` and falls back to `pane send-text` + `send-keys Enter` on `agent_not_ready`, which herdr returns for self-reported agents.
- Herdr status map: `working`/`blocked` → busy, `idle`/`done` → idle, no agent → unknown. `blocked` (an approval dialog) counts as busy because the turn is still in progress and the owner is watching.
- Herdr: after a prompt, if herdr's `state_change_seq` has moved but the adapter only ever saw idle, `status` returns `:busy` once. Without this, a turn that started and finished between two polls would leave the runner waiting forever.
- Herdr `alive?` is true while the pane's foreground process group is not the shell. Before the command is first seen running, it also counts as alive (startup).
- Herdr workspace: inside a pane (`HERDR_ENV=1`) the adapter uses `HERDR_WORKSPACE_ID`. Outside, it uses the workspace whose `worktree.repo_root` equals the invocation dir's git toplevel; otherwise it refuses with a hint.
- Herdr bind refuses `compatible: false` or `endpoint_compatible: false`, and warns on `server_binary_stale: true` (observed: client 0.9.5, server 0.9.1).

## Iteration 2 (a git worktree per run)

- The worktree is opt-in with one top-level line, `worktree` (optionally `worktree base: "<ref>"`, default `HEAD`). This was the owner's choice: hello-world and AT-1 to AT-3 are unchanged.
- The branch is `wf/<run>`. The path is `<state dir>/worktrees/<run>`, so it is covered by `.wf/.gitignore`; the main checkout's `git status` stays clean.
- The base ref is resolved to a commit at bind, before any event, so a bad base or a non-repository refuses the run without creating one. The resolved sha is recorded in `worktree.created{path, branch, base, head}`.
- A worktree starts from a commit: uncommitted changes in the main checkout are not carried into it.
- Worktrees and their branches are left in place when a run ends, like tabs. Merging and cleanup belong to delivery (iteration 8).
- The default agent cwd is the worktree plus the repo-relative directory `wf run` was invoked from. When the base commit lacks that directory (untracked, ignored, or a project nested inside another repo, like `tmp/demo` in wf), `wf run` refuses at bind, before any event: falling back to the worktree root put the agent in the enclosing repo (run r-12be). A relative `cwd:` resolves inside the worktree. Callables get `ctx.worktree`.
- `WF_WORKTREE` is now the worktree root (the invocation dir without a worktree), not the agent's cwd. The brief said "equal to cwd for now".
- `Wf::Git` is the only code that runs git (`toplevel`, `resolve`, `add_worktree`), using plain `git worktree add`. herdr is not used to create worktrees, so ATs exercise real git with the fake adapter.
- `:group` adapter capability: `group(path:, repo:, label:)` returns an opaque id, and `launch` takes `group:`. The runner opens one group per run right after `worktree.created` and records `group.opened{group_id, path, label}`. Adapters without `:group` (the fake) skip it.
- herdr `group` = `herdr worktree open --cwd <repo> --path <worktree> --label <run> --no-focus`. The workspace's initial shell tab is closed after the first role's tab opens. A failure to close it is ignored (cosmetic).
- AT harness: every AT runs in a fresh git repo (one deterministic commit holding `workflow.rb`). The temp dir is scrubbed to `TESTDIR` wherever it appears in a string, not only on exact match. An expected `ANY` matches any non-null value, generalizing the old `digest: ANY`. After every AT, each `worktree.created` is checked on disk against `git worktree list`, and every launch's cwd must lie inside it.
- An agent is never launched in a directory that does not exist. The runner checks the resolved cwd before `launch`; a missing one ends the run `error` without opening a tab.
- The herdr adapter compares the `tab create` response's `root_pane.cwd` with the requested cwd. On a mismatch it closes the tab and refuses before typing the launch command.

## Iteration 3 (a script step)

- `step :name, by: :script, run: "<command>"`. `run:` is a string or a callable (resolved by the runner and recorded in `script.started.command`). `turn_timeout:` bounds the script (default: the workflow's 30 min). `prompt:` is rejected on a script step, and `run:` on an agent step. `script` is reserved as an agent name.
- The command runs with `/bin/sh -c` in its own process group, in the run's default cwd (the worktree when there is one). On timeout the whole group gets TERM, then KILL after 5 s. Waiting uses `Thread#join(timeout)`, so the clock rule (no direct `Time.now`/`sleep`) holds.
- Stdin is one JSON object: `run`, `workflow`, `step`, `request`, `worktree`, `cwd`. Step inputs from earlier events (seam 4) will add a key later.
- Env: the runner's environment plus `WF_STATE_DIR`, `WF_RUN`, `WF_STEP`, `WF_WORKTREE` and PATH with wf's exe. `WF_ROLE` is removed, so a script cannot `wf done`: it reports by exit code.
- Exits: 0 → `done`, 2 → `escalate`, anything else or a timeout → `failed`. Without `on`/`fallback:`, `escalate` and `failed` end the run blocked. The `run.ended.reason` is now `exit_<exit>` generally (`exit_blocked` is unchanged for agents).
- "Event out on stdout": stdout, in full, is the step's result text (`step.reported.text_ref`). Structured stdout (typed exits with payloads) is left for `emits:`; since stdout is stored whole, that is an additive change.
- stdout and stderr are each capped at the blob cap, keeping the tail (where test summaries are) behind a `[wf: output truncated; …]` marker. `script.ended.truncated` records it.
- Events: `script.pinned{step, files}`, `script.started{step, command, cwd, input_ref, pins}`, `script.ended{step, rc, signal, timed_out, truncated, stdout_ref, stderr_ref}`, `script.refused{step, command, changed}`. The step then ends with a runner-authored `step.reported{step, exit, text_ref}`, the same event an agent step ends with.
- Pinning (the owner's choice): at run start, after the worktree exists and before any agent works, every token of a string `run:` that is a relative path containing `/` and names a regular file (`bin/test`, `./scripts/check.sh`) is hashed into `script.pinned`. At step time a missing or changed pinned file is not run. Instead the runner appends `script.refused` and the step exits `escalate`, with a message naming the file and both digests. Bare commands (`true`, `bundle exec rake test`) and callable `run:` values pin nothing. `wf trust` still covers `workflow.rb` only.
- The fake adapter gained a `write: {path, text}` action (confined to the launch cwd), so an AT or test can play an agent that edits files.
- The AT harness copies every non-meta file of an AT directory (such as `bin/test`) into the test repo, preserving modes. ATs run with the real PATH so scripts can find interpreters. `ANY` now also matches inside arrays.

## Iteration 4 (review as a second agent)

- No DSL change: a second `agent` plus a step `by:` it is the whole workflow change (AT-6). Review's default edges are `done → done` and `blocked → run blocked`. A reviewer who finds a problem posts `blocked` (decision B). Both tabs stay open at run end (decision C).
- The fake adapter keeps state per handle (`fake-tab-N`): status, liveness, env, cwd, and its own action queue. Each poll plays one action per tab, in launch order. A `roles: {<role>: {status_after_launch:, on_prompt:}}` block gives a role its own prompt queue, keyed by the launch env's `WF_ROLE`. Roles not listed there use the flat top-level `on_prompt`, so AT-1 to AT-5 are unchanged. `post:` takes an optional `from: <role>`, to post with another tab's env (the wrong-tab case). `prompts` now records `{role, text}`.
- `## Earlier steps` (decision A(a)) lists only steps the run has left with an accepted report. A rejected report, or a step in progress, is not listed. A result of at most 2000 characters is shown whole. A longer one is never cut silently (cycle prompt-shaping 02, decision B1): its header gains its size (`### review_5 (approve, 2148 characters; read the file)`), then its first 20 lines, at most 1,000 characters, then `[wf: <n> characters in all; read the whole result: <path>]`, the blob's absolute path.
- `WF_BASE` is set only for runs with a worktree, where the base is a recorded commit. Without one, the agent works in the live checkout, and no base was recorded, so none is invented. Scripts' stdin and env do not get the base or earlier steps yet (seam 4).
- The herdr root-shell-tab rule ("close it after the first role's tab only") was already covered by `test/herdr_adapter_test.rb` since iteration 2. Iteration 4 adds a real-herdr smoke test for two roles in one linked workspace.

## Iteration 5 (control flow in plain Ruby, and a human collaborator)

- The workflow block runs at run time, `instance_exec`ed against a `RunContext` whose `step` performs the step and returns a frozen `Result(step, exit, text)`; `step` and `exit` are Symbols, `text` is read back from the result's blob. `limits` also lives on the run context and applies from where it is called.
- Collaborators share one namespace: `agent`, `script` and `human` names may not collide. `by:` names one, and the executor is chosen by its kind. `by: :script` is no longer special; an inline `run:` gets an error pointing at `script :name, run:`.
- `exits:` defaults to `[:done]`. Agents and humans are offered the listed exits plus `blocked`; a script's `exits:` must be a subset of done, escalate and failed. Exit names must be lower-case words (`[a-z][a-z0-9_]*`), so they work as `exit=<name>`.
- `step.entered` is appended when `step` is called, with `from`, `trigger`, `cause_ref` and `turn` taken from the step left. When the block returns, the runner appends `step.entered → done` from the last step, then `run.ended done`. A block with no steps records `step.entered{from: nil, to: done, trigger: start}`. A step that ends the run (blocked, no_result, harness exit) still appends no `step.entered`, as before.
- A step that ends the run unwinds the block with `Runner::Halt`, which is an `Exception`, not a `StandardError`, so a `rescue` in the workflow's Ruby cannot swallow it.
- `step.entered.exits` is recorded only for agent and human steps, and only when the offered exits are not `[done, blocked]`. It is never recorded for scripts: the runner authors a script's result, so nothing checks it.
- Errors in the block end the run `error`. A DSL error's reason is its own message (it already names `workflow.rb:<line>`); any other error's reason is prefixed with the innermost `workflow.rb` frame.
- The "no agent status" warning moved from bind to the first agent step that would rely on the default `turn_timeout`, since `limits` is no longer known before the block runs.
- `WF_STEP` is gone from the agent env (owner decision D). The write path posts for the run's current step. Scripts still get `WF_STEP`, which cannot go stale for a single invocation. Scripts also get `WF_BASE` set or explicitly unset, so a run nested inside another run (dogfooding) never leaks the outer run's base.
- Authority reads only the log: the reporting role must equal the open `turn.started.role`. Check order is now: author, run, step, live, turn open, role, exit, already accepted. So an agent reporting during a script step is told "no turn is open".
- `script.pinned` is `{script, files}`: every declared script with a string `run:` is pinned at run start, whether or not a step runs it.
- Owner key: ed25519 via OpenSSL, `key.pem` (PKCS#8, 0600, created with `O_EXCL`) in `$XDG_STATE_HOME/wf/owner/` (dir 0700). `public_key` is the base64 raw 32-byte key; `key_id` is the first 16 hex digits of its SHA-256. `wf owner init` refuses to overwrite an existing key.
- `key_id` and `sig` are envelope fields of an owner event, next to `seq` and `ts`. The signed bytes are `JSON.generate` of the envelope with keys sorted at every depth, after a JSON round trip, without `sig` (so `key_id`, `run`, `id`, `seq` and `ts` are covered).
- `Signatures.verified` accepts an owner event only after a runner-authored `principal.bound{role: owner}` in the same log, and only with the same `run`, the same `key_id`, a `key_id` that matches the bound public key, and a valid signature. `Signatures.project(events)` is the one-line "fold with verification" every reader uses (runner, write path, `wf answer`, `wf status`, ATs).
- `principal.bound` comes right after `run.started`. A workflow that declares `human :owner` but has no owner key on disk is refused at bind, before any event, with "Run: wf owner init".
- A human step opens `turn.started{role: owner, turn: 1, prompt_ref}`, where the prompt is the step's `prompt:` verbatim, and waits with no timeout. The runner logs the question and `waiting for owner: wf answer <exit>|… "<text>"`.
- An owner's turn can only be answered by an `owner`-authored event: an agent posting with `WF_ROLE=owner` during it is refused (67), and its direct appends are inert.
- `wf answer`: `--run` defaults to the latest run. Text is optional (empty is allowed, unlike `wf done`), from the words or from stdin when it is not a TTY. Exit codes: 64 for usage, no key, or `WF_ROLE` set (an agent's env); 65 for an exit the step does not offer, or a key other than the bound one; 66 for text over the blob cap; 67 for no run, no open owner step, already answered, or no live runner; 68 for a store failure.
- AT harness: every AT gets an owner key in `<testdir>/state`, and an `owner: {on_turn: [...]}` script (actions `wait` and `post: {as: owner, exit, text}`) played through `Wf::Answer` in-process when an owner turn opens. Every AT also checks that each owner-authored event verifies. `expect_answer_results` checks `wf answer`'s exit codes.
- The dogfood `workflow.rb` now loops build → tests → review → owner approve until the owner answers `approve`. Running it needs `wf owner init` once, and `wf trust` for its new digest.

## Auto-delivery (AUTO-DELIVER.md)

- The dogfood workflow delivers without the owner: a reviewer `approve` followed by passing tests runs `bin/deliver`, which fast-forwards `master` in the main checkout. No wf change was needed: plain Ruby, `exits:` on agent and script steps, and scripts declared at the top of the file.
- `bin/deliver` refuses with exit 2 (the run ends blocked as `exit_escalate`) when: the worktree has uncommitted changes, the main checkout is not on `master`, there is nothing to deliver, `master` has moved, or the diff touches `workflow.rb` or `bin/`. Changes to the gate always go to the owner, because pinning protects only the current run and trust covers only `workflow.rb`.
- The gate paths are matched from the top of the repo (`:/bin/`), not from the script's cwd. The first draft missed a `bin/` change when the run was started from a subdirectory.
- A refusal ends the run (A(a)), `master` is hard-coded (B), and branches and worktrees are left in place (C). These were the proposal's recommendations, taken without an owner answer.

## Iteration 6, slice 1 (`wf inbox`)

- `Wf::Inbox.build(store, owner_key_id:, now:)` is the TUI's main screen as a pure function over the store (events, blobs, `live?`), with no clock and no gem. `Inbox.render` is the plain text `wf inbox` prints; the TUI will render the same entries.
- Stale wins over waiting: a running run with no lock holder is `stale` even if an owner turn is open, because `wf answer` would refuse it (no live runner). The lock is per state directory and does not name its run, so while it is held only the newest running run (by first-event `ts`) counts as live; every older running run lost its runner without a `run.ended` and is stale. Recording the run id in the lock would be exact, but the lock is taken before the run id exists; this is enough for one runner per directory.
- A missing or malformed blob shows as `(blob <sha> missing)` in its entry instead of failing the whole inbox.
- Known gap, out of this slice: `wf answer --run <old>` checks only that some runner holds the lock, so it can still append to a crashed older run. The inbox no longer offers that command for it.
- "Newest first" orders by the run's first event `ts`, as `latest_run` does.
- Cycle tui-mvp 01: the inbox moved to `Wf::Views::Inbox` (`lib/wf/views/inbox.rb`), where the pure view models live. `render` now takes `now:` too, so a stale entry can say how long ago its last event was without reading a clock. Waiting questions and blocked result text show only their first line, plus `…`; the full text is for the run view (iteration 02).
- Without an owner key `wf inbox` still works and marks every waiting entry read-only, instead of refusing as the TUI will; a status-line poller should not fail on a fresh machine.
- Exit codes: 0 empty, 1 something listed, 2 when the store cannot be read (so a poller can tell "needs you" from "broken").

## Cycle tui-mvp 02 (`wf show`)

- `Wf::Views::Run.build(store, run:, now:)` (`lib/wf/views/run.rb`) is the run screen as a pure function; `Run.render` is what `wf show` prints. The "only the newest running run is live" rule moved to `Views.live_run` (`lib/wf/views/support.rb`), shared with the inbox, so both say `stale` for the same runs.
- Step rows read the log, not the workflow: a row's outcome and ref come from the accepted report that the next `step.entered.cause_ref` names, or, for the last row, from the projection's accepted report. The last row of a running (or stale) run is `open`; a row with no accepted result (the terminal `done` row, a `no_result` block) has no outcome. Duration runs to the next `step.entered`, else `run.ended`, else `now`.
- Who performs a step: `script <name>` when a `script.started` follows it (named through the matching `script.pinned`, else by its command, which covers logs from before the `script: true` marker); `human <role>` when the turn's role has a `principal.bound`; else the turn's role. A step that opened no turn has none.
- The tail's one-line summary is `key=value` for each non-nil payload field; 64-hex refs are cut to 12 characters, other values to their first line and 40 characters, with `…`.
- `wf show <run> <ref>` resolves only refs that appear as a 64-hex `*_ref` value in that run's log, at any depth (so not `cause_ref`, and not the workflow digest). It refuses a prefix under 8 hex characters, an unknown one, and an ambiguous one, each with exit 1. `Views::Run.find_ref` does this so the TUI can reuse it.

## Cycle tui-mvp 03 (`Wf::Actions::Answer`)

- `Wf::Actions::Answer.call(store:, run:, exit:, text:, key:)` (`lib/wf/actions/answer.rb`) returns `Ok(event)` or `Rejected(code, message)` (both `Data`), and never raises for an expected rejection. `wf answer` keeps argument parsing, the `WF_ROLE` refusal, key loading, reading stdin, and output, and prints the action's message unchanged.
- No `clock:` argument, unlike the iteration file: the store already carries the clock that stamps `ts`, so a second one could only disagree with it. Callers build the store with the clock they want.
- The action also refuses an empty exit (64, the CLI's usage line) and a nil key (64, `wf: there is no owner key. Run: wf owner init`), so the TUI gets the same codes. The CLI catches both first, with its own text naming the key directory.
- `wf answer` now reads stdin before the store checks rather than after them, so a rejected answer still consumes piped input. Nothing is recorded either way.

## Cycle tui-mvp 05 (`wf tui`)

- The TUI runs on the tty-\* trio (`tty-reader`, `tty-cursor`, `tty-screen`), the owner's pick over the spike's `ratatui_ruby`: pure Ruby and MIT, no Rust toolchain, no LGPL (SPIKES "TUI gem spike").
- The tty gems are required only by `lib/wf/tui.rb`, and `wf tui` requires that file lazily, so every other command runs without them.
- `App` is a `Data`: `update` returns a new state. Events are the symbols `:up`, `:down`, `:enter`, `:quit` and an `App::Poll` (entries, now, error). `:enter` does nothing until the answer form (06).
- A vanished selected run moves the selection to the first entry after it in the old list that still exists, else to the new last entry.
- A poll that raises `Store::Error` keeps the previous entries and shows `error: <message>` on the bottom line in place of the key help, instead of crashing the TUI.
- Rows reuse the inbox's text: `[read-only]` sits before a read-only entry's question, a blocked row carries the first line of its result text, and a stale row says `last event <age> ago (no runner)`. One character is one column (no wide-character handling). When the list is taller than the screen it scrolls to keep the selection visible.
- `Input#next_event` returns `:quit` at end of input, so a closed stdin cannot spin the loop. The Painter uses the alternate screen (`\e[?1049h`/`l`) and hides the cursor while open; neither is a clear.

## Cycle tui-mvp 06 (answering from the TUI)

- `App` stays pure: Ctrl-S only sets `app.submit` (`App::Submit`: run, exit, text). The loop runs `Actions::Answer` with the owner key and feeds the result back as `App::Answered`; while a submit is pending, form keys are ignored. After an `Ok` the loop polls the store at once rather than waiting for the next tick.
- Keys: Ctrl-S submits (Enter is taken by newlines in the text box; raw mode turns off XON/XOFF, so Ctrl-S reaches the TUI), Tab and right pick the next exit, left the previous one (both wrap), Backspace deletes a character, Esc cancels, Ctrl-C quits from anywhere. The text box has no cursor movement: it appends and deletes at the end.
- `Input` now yields printable characters as one-character Strings instead of dropping them, and `q` is a String too: the App quits on it only on the inbox, so `q` can be typed in the form.
- The form offers every exit the step has, in the step's order, starting on the first. It copies the entry's run, step, question and exits when it opens, so a poll that drops the entry (the step closed while typing) leaves the form open, and submitting then shows the action's rejection.
- On a short screen the form cuts the question from the bottom, so the exits, the text and any rejection stay visible. Long lines wrap at the screen width.
- Enter on a read-only entry, a `blocked` one or a `stale` one sets a one-line notice in place of the key help (for `blocked` and `stale`: `see wf show <run>`); the next key clears it. An `Ok` leaves `answered <run>: <exit>` there.
- `Tui.run` and `Tui.start` take `key:` (the loaded `OwnerKey`) next to `owner_key_id:`; `wf tui` passes both.

## Cycle tui-mvp 07 (the run view in the TUI)

- `App` has five modes: `:inbox`, `:runs`, `:run`, `:pager`, `:form`. Esc goes back one level (pager to run view, run view to wherever it was opened from, runs list to inbox, form to inbox or run view). `q` quits from every mode but the form, where it is text.
- The App still does no I/O. It says `wants_poll?` when its mode shows a run view or runs list it does not have yet, and the loop polls at once; otherwise the run view is polled each tick with the inbox, and the runs list only while it is shown. A blob is asked for with `app.load` (`App::Load`) and comes back as `App::Loaded` (text, or the store's error, shown on the bottom line). After an answer from the run view, the loop polls at once and the form returns to the run view.
- `a` on the run view uses the inbox's entry for that run, so "waiting and yours" means exactly what it does on the inbox. Without one it says `<run> is not waiting for an answer`.
- The runs list is `Wf::Views::Runs.build(store, now:)` (`lib/wf/views/runs.rb`): newest first by first event, state as the projection says except `stale` for a running run no runner holds, and age since the first event. There is no `wf runs` command; `wf status` and `wf show` already cover one run.
- The TUI's run view reuses `wf show`'s text: `Views::Run.render` is split into `header_lines`, `step_rows` and `sections_after_steps`, and the Frame marks the selected step row in its indent. The header stays put; the rest scrolls to keep the selected row visible. Enter on a step row with no result says so instead of opening an empty pager.
- The pager wraps lines at the screen width (nothing is cut) and expands tabs to 8 columns; control characters still show as spaces. The App learns the screen size from `App::Resize`, which the loop sends when it changes, so scrolling stops at the last line and a smaller screen keeps it reachable. Its title says `lines a-b of n`.
- `Input` maps PgUp, PgDn, Home and End; space pages down in the pager.

## Cycle tui-mvp 08 (end to end; the cycle)

- The cycle's slices are `cycles/archive/tui-mvp/01-inbox.md` to `08-end-to-end.md`, under `cycles/archive/tui-mvp/00-overview.md`; each has its own section above (Iteration 6 slice 1 covers 01). The MVP is complete: identity, the live inbox, answering, the run view and blobs, and one end-to-end test.
- `test/tui_end_to_end_test.rb` runs AT-7 with `AcceptanceRun.new(dir, tmp, scripted_owner: false)` and answers from the TUI. The runner and the TUI share one process and one fake clock: the TUI's real loop (`Tui.run`, the real `Input` over a pipe, `App`, `Frame`, the real `Painter` on a `StringIO`) runs in a Fiber that is resumed once per runner tick. The only test double is a wrapper around `Input` that yields to the runner where the loop would wait for a key, so the interleaving is deterministic without threads or real time. Keys go into the pipe when the last painted frame shows what the next stage expects.
- AT-7 is unchanged, and its `expected_events.yml` matches with the owner events coming from the TUI. No production code changed in 08.
- `check_events` and its helpers moved from `AcceptanceTest` to a `CheckEvents` module in `test/support/acceptance.rb`, shared by both tests. `AcceptanceRun#call` takes a block that runs just before the runner starts, so a test can hook clock ticks and read `owner_key`.

## Old logs without the script-step marker

- Logs recorded before `step.entered` carried `script: true` (r-777d, r-81ff) projected their runner `step.reported` as an anomaly. The fold now treats a step without the marker as a script step once a runner `script.started` names it before any turn opened in it, so those logs project as they did when recorded. A marked step keeps the marker rule; the gap this leaves is in LEAKS.md §17.

## Cycle run-limits 01 (`halt`)

- `RunContext#halt(message)` calls `Runner#halt!`, which raises the existing `Runner::Halt` with `Ended(cause: blocked, reason: halted, message:, rc: 1)`, so a workflow `rescue StandardError` cannot swallow it and the usual `finish` path runs.
- A message that is not a String, or is empty or only whitespace, is a `DSL::Error` naming `workflow.rb:<line>` (the run ends `error`, rc 2). The message is cut to 300 characters, like other reasons; it is stored as given otherwise (not stripped).
- `run.ended.message` is written only when present, so every other `run.ended` (and every AT event) is unchanged.
- The projection keeps it as `halt_message`, set only for `blocked`/`halted`; `to_h` is unchanged.
- `Views.blocked(reason, halt_message)` formats `halted: <why>` for `wf status` and the run view's header (so `wf show` and the TUI's run screen). The inbox entry's `text` is the halt message in place of the last result text, which the inbox and the TUI's inbox row already show.

## Cycle run-limits 02 (`entries`)

- The projection keeps `entered`, a count per step name of runner-authored `step.entered` events (`to`), including `done`. Agent-authored ones never reach it, because they are anomalies before the runner branch. `to_h` is unchanged.
- `RunContext#entries(name)` reads `Runner#projection.entered[name]`, a fresh fold of the log on each call; there is no counter in Ruby.
- "A valid step name" means what `step` accepts: a Symbol or a String, and not `done` or `blocked`. Anything else is a `DSL::Error` naming `workflow.rb:<line>`. Any other name returns 0 until the step is entered.

## Cycle run-limits 03 (step cap)

- `max_step_entries: 5` joins `DEFAULT_LIMITS`, so `limits` accepts it like the others; `nil` or a positive integer, anything else a `DSL::Error` naming `workflow.rb:<line>`.
- `Runner#cap!` runs first in `perform`, reading `projection.entered` (the same count `entries` reads), so a resumed run counts the same and the refused entry is never recorded.
- The message uses a real ordinal ("a 3rd time", "a 6th time") rather than a literal `<n+1>th`.
- The projection's `halt_message` is now set for any blocked reason in `MESSAGE_REASONS` (`halted`, `step_limit`), so every view shows the cap's message the way it shows a halt's.

## Cycle run-lifecycle 01 (the lock names its run)

- `Store#claim(run)` rewrites the open lock file to `<pid> <run>\n`; it raises `Store::Error` outside `with_run_lock`. `Runner#start` claims right after `new_run_id`, before `workflow.bound`.
- `Store#live_run` reads the second word of the lock file only while the lock is held; a lock left behind, or held but unclaimed, is nil.
- `Store#not_live_reason(run)` builds the refusal both write paths print. A held lock with no run named yet gets its own wording ("the runner holding <lock> has not named its run"), still `BAD_STATE`.
- `wf status`'s "(no live runner)" also uses `live_run == run`.
- The stale label in the inbox and the run view now reads "(no runner holds this run)", not "(no runner holds the lock)", because a stale run's lock can be held by another run. The state is `stale` as before; no AT pins this text.

## Cycle run-lifecycle 02 (agent steps are marked)

- Owner's decision A1: `Runner#enter` takes `script:` as true, false or nil; nil (only `done`) records no key. Agent and human steps pass `script: false`.
- The projection's `script_step` is now three-valued: true or false from the marker, nil for a pre-marker step. Only nil lets a `script.started` make the step a script step, so a marked agent step ignores a forged one.
- The rejection reuses the existing anomaly text ("which is not a script step; ignored").
- Checked by hand: all 18 runs under `.wf/runs/` on this machine fold to the same state and anomalies before and after the change.

## Cycle run-lifecycle 03 (`wf clean`)

- Decision C was left open; `wf clean` follows its recommendation as written.
- `Wf::Clean` does the work; `CLI#clean` parses arguments and builds it. `CLI.new` takes an optional `adapter:` so tests inject the fake; otherwise it is `Adapters::Herdr`, unbound (closing and checking a tab need no workspace).
- The repo is the main worktree (`Git.main_worktree`, the first entry of `git worktree list`), so a recorded base of `HEAD` means the owner's checkout even when `wf clean` runs from inside a run's worktree. "On the base" is `git rev-list --count <base>..<branch>` being 0, the same test as `merge-base --is-ancestor`, and it gives the count to print.
- `Adapter#tab_exists?` joins the interface (herdr already had it). The fake adapter gains `open_tabs:` (tabs left by earlier runs) and `unreachable:` (`close` and `tab_exists?` raise). Clean closes only tabs that still exist, so "already cleaned" (no worktree directory, no branch, no open tab) prints nothing.
- herdr groups (the per-run herdr workspace) are not closed; the slice names only tabs.
- `--force` on a running or stale run prints the refusal and exits 1, since the one thing asked for was not done. A run that is merely skipped without `--force` does not change the exit code.
- A git error for one run prints `<run>: failed: ...`, exits 1, and does not stop the other runs.
- The live run (`Store#live_run`) is left alone before the ended check, because the runner appends `run.ended` before it releases the lock (review of r-d3a9).
- When herdr cannot be reached, a run with no worktree and no branch left is skipped quietly (exit 0), so a second `wf clean` stays quiet; its tabs are still in the log for a later clean once herdr is back. A run with git work left still says `tabs left open (...)` and exits 1.
- Line shapes: `cleaned: ...`, `would clean: ...` (`--dry-run`), `left alone: ...`, with `; tabs left open (...)` and `; threw away <branch> at <sha> (... recover with: git branch <branch> <sha>)` appended when they apply.

## Cycle run-lifecycle 05 (`wf dismiss`)

- Decision D was left open; `wf dismiss` follows D1 and refuses a run with no owner key bound.
- `Wf::Actions::Dismiss` holds the checks and the append, as `Actions::Answer` does for `wf answer`, so the TUI can call it later. `CLI#dismiss` parses arguments, loads the key and prints the event id.
- Like `wf answer`, it refuses when `WF_ROLE` is set (an agent must not dismiss for the owner), with `ENV_MISSING`.
- The checks run in the slice's order: usage, no key, no such run, not blocked, no bound owner, wrong key, already dismissed. A note over `Store::BLOB_CAP` is `BAD_SHAPE`, as for an answer.
- "Not blocked" names the state the views would show: `running` for the live run, `stale` for a running log the lock does not name, else the ended cause (`done`).
- The fold's anomalies: an owner `run.dismissed` that is unsigned or wrongly signed gets the usual "not signed" text; one while the state is not `blocked` (before `run.ended`, or after a `done`) is "run.dismissed before the run ended blocked"; a second one is "already dismissed at #<seq>". Any other author keeps "may not write run.dismissed".
- `wf show` prints `dismissed: #<seq> <age> ago  <first line of the note>`, with no trailing note when there is none.

## Cycle parallel-runs 01 (a lock per run)

- Decision A was left open; the lock follows A1, `runs/<run>/lock`, next to the run's log.
- Brief rule 6 ("runs are serial: a lock on the state directory refuses a second live run") is replaced: each run holds its own lock, and two runs in one state directory run side by side. See LEAKS §20.
- `Store#claim_run(ids)` yields the claimed id and holds the lock for the block. `CLI#run` loads the workflow first (so `wf run` with a bad workflow name claims nothing), then claims and calls `Runner#start(request, run:)`. `Runner` no longer takes `ids:`. The runner sets its run id after `bind`, so a refusal there (no repository, no owner key) still raises and writes no event.
- `claim_run` waits (blocking `LOCK_EX`) for the lock of a directory it just created: no other runner can hold it, and a reader checking liveness holds a shared lock only for an instant. `Store#hold_run(run)` takes an existing run's lock without waiting and raises `Locked` (`wf: run <run> is already live`); tests use it to stand in for a runner.
- Liveness is "an exclusive `flock` is held on the file", read with a non-blocking shared lock, as before. `not_live_reason` keeps its codes; the message is `run <run> is not live (no runner holds its lock)` (or `the run ...` with no run id). The "the runner holds <other>" message is gone.
- An old `<state>/lock` that someone holds but that names no run makes no run live, and still refuses a new claim.
- `Store::Error` from `wf run` (such as `wf: could not generate an unused run id`) is printed like the other start errors, exit 1.
- Git: two runners adding worktrees at once did not fail on a git lock (30 runs of the two-run test, and 40 rounds of two simultaneous `git worktree add` by hand), so `Git.add_worktree` has no retry.

## Cycle parallel-runs 02 (answering among several runs)

- `Views.waiting_on_owner(store)` (in `views/support.rb`) is the one test for "waiting on the owner": live, running, an open turn whose role is `owner`, an owner key bound, no report yet. It returns `Waiting(run, step, exits, question, bound_key_id, opened_at)`, newest run first. `Views::Inbox.build` makes its `waiting` entries from it, and `Actions::Answer` picks from it when no run is named.
- The inbox's old test was "a bound human's turn" (`principals.key?(turn_role)`). Only `:owner` can be a human today, so narrowing it to the owner changes nothing; a second human would need its own `waiting_on_<role>`.
- No `--run` and nothing waiting is one message whether the directory has no runs or only runs not waiting: `wf: no run is waiting on the owner in <state dir>.` ("no runs in" is gone). It is `BAD_STATE`, like the several-runs refusal.
- The several-runs refusal pads the commands to one width, so the `#` comments line up, and ends with `wf: nothing was recorded.` like every rejection. The comment is `<step>: <first line of the question>`, cut by `Views::Inbox.first_line`; just the step when there is no question.
- Without `--run`, checks that only make sense for a named run (wrong key, not live, no owner step open) cannot fire: such a run is never picked. Their tests now name the run.
- The TUI's `live <n>` is `store.live_runs.size`, carried on `App::Poll` (`live:`, default 0) and kept on the App with the entries. A poll that fails keeps the last count.

## Cycle parallel-runs 03 (behind at the gate)

- Decisions C and D were left open; the change follows both recommendations: `flock(1)` on `<git common dir>/wf-deliver.lock`, waiting 60 seconds, and a behind round counts toward the 3-round cap (`entries(:build)` / `rounds_N` already count it).
- `WF_DELIVER_LOCK_WAIT` sets the wait (default 60), for the tests. The timeout message uses the actual wait: `not delivered: another delivery held the lock for <n>s`, exit 1.
- The lock is taken before every check, and needs `git rev-parse --git-common-dir` to work first. Outside a repository `bin/deliver` now fails (exit 1, git's own error) instead of refusing "not on a branch".
- `behind: master moved to <short sha of master> since the branch left it; ...`: the sha is master's current head.
- In `fix` and `gated`, the deliver step moved inside the loop and now lists `exits: [:done, :escalate, :failed]`, because Ruby has to see an escalate to tell behind apart (B1). So a non-behind refusal or a failure can no longer end the run with reason `exit_escalate`/`exit_failed`; it ends with `halt "deliver <exit>: <text>"` (reason `halted`). The inbox, `wf show` and the TUI show that message, which is bin/deliver's own first line, as before.
- In `gated`, `changes` at approve now goes round with `next` instead of falling through to the loop's end; the owner's approval comes before every delivery, including after a rebase.
- In `cycle`, a delivery that comes back behind after an `undelivered_N` retry also goes back to build.
- The build prompt's sentence lives in one local (`rebase`) in `workflow.rb`, not a constant, so loading the file twice does not redefine anything.
- `since` and the `$WF_BASE` review diff are gone from `cycle`: every `review_N` uses `git diff master...HEAD`.
- The cycle test's stub deliver reads line N of a committed `deliver-says` file on its Nth call (a counter in the git common dir) and prints it with exit 2 when it is not empty.

## Cycle parallel-runs 04 (two runs, both delivered)

- Cycle parallel-runs 04 was the first time two runs were delivered side by side.
- There is no `wf runs` command. The cycle's text said `wf runs` for the TUI's runs list (`r`, `Views::Runs`); the slices now say that, and 04's README request was rerun against the runs-list sentence (the first attempt, r-6c98, blocked on it and was dismissed).
- Snags met while closing the cycle, left for later cycles:
  - A `wf tui` started before 01 keeps the `lib/` it loaded. It still judged liveness by `<state>/lock`, so a live run showed as `stale` and could not be answered until the TUI was restarted. Candidate for TUI v2 (roadmap 5): notice that `lib/` changed and say to restart.
  - The checkpoint's `again` says "set its Status:" but not where. `bin/cycle pick` reads the run's worktree, so a Status set on master loops (r-40a8 asked `checkpoint_1` to `checkpoint_3` for 04) until the worktree is fast-forwarded or the cycle is stopped.
  - The old `<state>/lock` still names r-2455. Nothing holds it, so it makes no run live; it is safe to delete.

## Cycle ask-the-owner 01 (ask and reply)

- `question.delivered` also records `prompt_ref`, the text typed into the tab (as `turn.started` does), so the log shows what the agent was told and AT-8 checks it with `prompt_includes`. The slice named only `{question}`.
- "Open" means asked and not yet delivered. Decision E refuses a second ask while one is open; once the answer is delivered the agent may ask again in the same step, and the new question replaces the delivered one in `State#question`.
- `run.ended` closes the question too, not only `step.entered`: a run that ends blocked with a question open must not leave it in the inbox. `wf reply` then says it was asked in a step that has ended.
- The fold keeps the last closed question (`closed_question`), so `wf reply` can name the step; it is bookkeeping, not in `to_h`.
- The ask line in the turn prompt goes after "Run exactly one of these, then stop.", so "these" still means the finishing commands. `Render.answer` repeats the finish lines and the ask line.
- `wf ask` from a script step (the contract without `WF_ROLE`) is refused with 64 and points at exit 2 (escalate), per decision D. With other parts of the contract missing it is the usual 64.
- `wf reply` checks in this order: usage, key, run exists, open question (or closed), bound key, empty or too long text, already answered, liveness. "Already answered" is `wf: the question in run <run> was already answered at #<seq>.` (67).
- The question's answer is delivered when the agent's status is `idle` or `unknown`, without needing a fresh idle edge; a waiting agent is already idle.
- `Actions::Reply` refuses an already answered question even before delivery; there is no way to change an answer.
- The fake adapter's `ask` action results go to `ask_results`, the fake owner's `reply` results to `reply_results` (0 or the rejection's code); `expect_ask_results` and `expect_reply_results` in a script check them.

## Cycle ask-the-owner 02 (questions in the inbox and the TUI)

- An `asked` entry's age counts from the `question.asked` event (`Asked#asked_at`), and its step is the question's step.
- In the inbox the order of precedence is stale, waiting, asked, blocked; a run is only ever one of them (an owner turn and an agent turn are never both open).
- `wf reply` without `--run` refuses with 67 (`BAD_STATE`) when none or several questions are open, like `wf answer`. `wf reply --run` with no id is the usage message, now `usage: wf reply [--run <id>] <text>`.
- The several-questions listing pads the commands to one width, then `# <step>, <role>: <first line>`, newest run first, as `wf answer`'s does.
- The run view's question row is `    asked: <first line>`, then two spaces and `answered` or `delivered`. It goes after the step rows, since an open question always belongs to the current step, which is the last row. The `asked:` header line from 01 stays.
- The TUI's reply form is `App::Form` with `kind: :reply`, no exits and the asking role in the title (`reply <run> <step> <role>`). `App::Submit` gained `kind`, and `Tui.submit` sends a `:reply` to `Actions::Reply`. Tab does nothing on the reply form, and its footer leaves out `tab exit`.
- `a` on the run view replies too, when the viewed run is an `asked` entry.
- The pager shows `<role> asked (#<seq>):`, the question, and then `The owner's answer:` with the answer once there is one. Its title is `<run>  <step>  question`.
- `test/tui_end_to_end_test.rb` also drives AT-8 with no scripted owner and replies from the real loop; the events must be exactly AT-8's.
- A full `rake test` failed once without showing which test, then passed four times in a row. It was not reproduced.
- With an owner bound, the turn prompt tells the agent to `wf ask` and stop when something only the owner can fix stops it (a locked signing key, a login, a permission prompt, a missing secret), and keeps `wf blocked` for a step that cannot be done at all, even with the owner's help. In r-152d dev ran `wf blocked` on a GPG signing timeout the owner could have fixed in a minute. Without an owner the blocked line is unchanged; `Render.answer` uses the owner's lines, since an answer only comes in a run with an owner.

## fix and gated: a blocked build or review asks the owner

- In `fix` and `gated`, `build` exits `[:done, :blocked]` and `review` `[:approve, :changes, :blocked]`. Either one blocked runs `unblock` (owner, `[:retry, :stop]`) instead of ending the run: `retry` goes round again with `next`, so the rebuild counts toward the 3-round cap and dev's next build sees the owner's text under "Earlier steps"; `stop` halts with `the owner stopped the run at <step>`. A blocked review goes back to build, not to review, so the owner's fix is rebuilt and reviewed from the top. `cycle` is unchanged (`question_N`, `undelivered_N`). bin/deliver refuses this change since it touches `workflow.rb`; the owner merges it by hand.
- The owner prefers the word 'ask' (not 'question') for a question an agent asks mid-turn.

## cycle: the owner checkpoint says what it asks

- r-a8c4's checkpoint showed the request boilerplate and the Status: line twice, and the owner could not tell what it asked. Now `bin/cycle pick` (exit 2) keeps line 1 as the request for dev, then prints `Slice NN <title> waits on you: <Status:>`, a blank line, the slice's Goal, and the first fenced block under `## The run` (after `To run it yourself:`). `checkpoint_N`'s prompt starts with the "waits on you" line, since the inbox and the TUI show only the first line, and lists one plain line per exit. A slice whose Status: says it runs by hand (`/by hand/i`) offers only `again` and `stop`: dev cannot run a check meant for the owner. bin/deliver refuses this change since it touches `workflow.rb`; the owner merges it by hand.

## The owner delivers a gate change from the TUI

- A change to the delivery gate (`workflow.rb`, `bin/`) no longer ends the run blocked for a hand merge. bin/deliver's gate refusal, which now includes the gate diff cut at 200 lines, or the runner's `wf: not run:` refusal of a changed, pinned bin/deliver, asks the owner `gate` (`gate_N` in cycle) with `merge` or `stop`. `merge` runs `deliver_gate`, the main checkout's `bin/deliver --gate` (master's, trusted, and unpinned because its `run:` is a lambda). `--gate` skips only the gate check, and prints `trust it: wf trust <digest>` when workflow.rb changed. Only the trusted workflow calls `--gate`, after a signed owner merge. bin/deliver refuses this change since it touches the gate; the owner merges it by hand.

## cycle: pick reads a slice's Status: on master too

- The owner sets a by-hand slice's Status: on master, but `bin/cycle pick` read only the run's worktree, so it picked the same slice again (r-40a8 asked `checkpoint_1` to `checkpoint_3`). Now pick counts a slice done when its Status: says done in the worktree or on master (`git show master:<path>`); when that fails (no repository, no master) the worktree alone decides. `show` and `run` still read the checkout they run in. bin/deliver refuses this change since it touches `bin/`; the owner approves it at the gate step (or merges it by hand).

## The gate step always shows the gate diff, and finds the main checkout from a subdirectory

- After the runner's `wf: not run:` refusal of a changed, pinned bin/deliver, the owner's gate prompt said "read it" with nothing to read. Now the workflow runs `gate_diff` (`gate_diff_N` in cycle) first: the main checkout's new `bin/gate-diff` (callable `run:`, so master's and not pinned), which prints `git diff master...HEAD -- :/workflow.rb :/bin/` from the run's worktree, cut at 200 lines like bin/deliver, or `no gate change`, exit 0. Its output follows the refusal line in the prompt. bin/deliver's own gate refusal already carries the diff and runs no extra step; bin/deliver is unchanged (a later change can make it call bin/gate-diff).
- `deliver_gate` and `gate_diff` resolved the main checkout as `ctx.invocation_dir`, wrong when `wf run` started in a subdirectory. The runner's LaunchContext now has `repo_root:` (the top level bind finds; nil without a worktree), and the workflow uses it, quoted for /bin/sh. This change touches the gate; the owner approves it at the gate step.

## cycle: the checkpoint's done marks the slice

- A by-hand slice's checkpoint offered only `again` and `stop`, and only a shell could write the Status: line `again` waits for (r-2d68 asked `checkpoint_7` to `checkpoint_9` in tui-v2 07). Now every `checkpoint_N` offers `done` first: `mark_N` runs `bin/cycle mark`, which sets the slice's Status: to `done (<the owner's text, lines joined by spaces>).` (`done.` with no text) and commits it on the run's branch as `cycles: <cycle> <NN> done (marked at checkpoint)`; `deliver_N` then delivers it as any iteration's delivery (gate, `undelivered_N`), and pick goes on. mark refuses a slice with no Status:, one already done, and one whose Status: does not mention the owner; a failed mark halts the run with its message, which mark prints on stdout for that reason.
- wf's script input had no earlier steps' text, so a script step takes `input:` (a hash; scripts only), which reaches the script under `"input"` in its JSON; without it the JSON is unchanged. The cycle passes `input: { pick: <pick's request line>, note: <the owner's text> }`. `bin/cycle mark` stays a string `run:`, so it is pinned like pick.
- A behind delivery of the mark goes to `build_N`, as every behind does; dev's prompt says the slice is already marked done, so dev only rebases. This change touches the gate; the owner approves it at the gate step.

## Cycle tui-v2 01 (out of date)

- The code stamp (`Wf::Tui::CodeStamp.of`) is the newest mtime of the files under `lib/` and of `exe/wf`, from the gem's root (`File.dirname(CLI::BIN_DIR)`), not the cwd. A file that vanishes between the glob and the stat counts for nothing; nothing readable gives nil, which never counts as newer. The loop compares `>` against the stamp read at start, so a deleted file does not make the TUI outdated.
- `outdated` sticks in the App once a poll sets it: the running code cannot become current again, so a later poll without it, or a failed poll, keeps it.
- When the top line is too narrow for the message, the start (owner and state directory) is cut so the line still ends with `wf changed on disk; R restarts`; `live <n>` is dropped first.
- `R` restarts from the inbox, the runs list, the run view and the pager; in the form it is text. Before `outdated` it does nothing, silently.
- The command line exec'd is `RbConfig.ruby`, the absolute `$PROGRAM_NAME` and `ARGV`, through `Kernel.exec(env, *argv)` (no shell), with the CLI's env. Running the script through ruby, rather than exec'ing `$0` directly, works whether or not it is executable. The loop closes the painter (alternate screen off, cursor shown), then `Tui.start`'s restart leaves raw mode (`cooked!`) and execs. Checked in a real pty: the notice appears after touching a file under `lib/`, `R` re-enters the alternate screen in the same process, and the new TUI's top line is plain again.

## Cycle tui-v2 02 (read it all)

- `App::Pager` gained `back:` (default `:run`), the mode Esc returns to: `:form` for ctrl-o, `:inbox` for a blocked entry, `:run` for a step result or a question row. The form stays in the App while the pager shows, so its text, exit choice and rejection message come back untouched. Ctrl-O works on the reply form too.
- The `<n>` in `[ctrl-o reads all <n> lines]` is the pager's line count (tabs expanded, wrapped at the screen width), so it matches the pager's `of <n>`. The marker takes the question's last visible line; with no room for the question at all, neither shows.
- The help line always lists `ctrl-o read all`, since ctrl-o works whether or not the question is cut. At 66 columns FORM_HELP no longer fits a 60-column screen and loses `cancel` there; the form frame test checks the help line at 80 columns.
- A blocked entry whose text is nil or empty keeps the old notice.
- verify_2 failed once in `ParallelRunsTest#test_two_runs_end_to_end_share_a_state_directory` (1 in 40 locally), unrelated to 02. After the barrier, one runner could send its prompt, finish and release its lock before the other read `live_runs`, which then saw only itself. A second barrier, after each thread reads `live_runs` and before it sends, closes the race; 0 failures in 150 runs. This may be the unexplained one-off in ask-the-owner 02.

## Cycle tui-v2 03 (blocked runs)

- The dismiss form is `App::Form` with `kind: :dismiss`, no exits and the entry's `reason` (a new Form field). Its question is the blocked text, so ctrl-o reads it in the pager, titled `<run>  <step>  blocked: <reason>`. `App::Submit` of kind `:dismiss` goes to `Actions::Dismiss` in `Tui.submit`; an Ok repolls at once, as an answer does. Its help line is `enter newline  ctrl-o read all  ctrl-s dismiss  esc cancel`.
- `d` on the run view uses the inbox entry for the viewed run; with no blocked entry (not blocked, or already dismissed) it gives the same notice as on the inbox.
- `Wf::Clean#call(run:)` cleans one named run, never forced. `Clean.line` runs it into a buffer and returns the last line printed, the same line `wf clean` prints for that run, or `<run>: nothing to clean` where `wf clean` prints nothing. The CLI hands the TUI a lambda built from the same repo and adapter lookup `wf clean` uses (`clean_repo`, `clean_adapter`), so the two cannot drift apart. The `left alone` lines still mention `wf clean --force <run>`, which stays a shell command (decision D).
- The clean runs in the loop, between keys. A herdr that is slow to answer holds the screen until it returns; that is acceptable for a one-key action.
- The runs list's state column says `dismissed` for a dismissed run (stale still wins for a running log no runner holds). `wf status` and `wf show` are unchanged.
- The inbox help line becomes `up/down select  enter read  d dismiss  v run  r runs  q quit` while a blocked entry is selected.

## Cycle tui-v2 04 (trust)

- `Wf::Trust.digest` is new (the slice names it); `Loader.digest` now calls it. `Trust#trust!(digest, note:)` was already the one "trust this digest, with this note" function: `wf trust` and the TUI both call it, `wf trust` with its `trusted <time> from <cwd>` note and the TUI with the commit's short sha.
- `Wf::Tui::WorkflowTrust` does the I/O: the digest check (nil without a `workflow.rb`), the review text, and a trust that re-reads the file first and returns `:changed` when its digest moved. The loop checks on every poll, so `untrusted` clears by itself after a `wf trust` in a shell too. Unlike `outdated`, it is not sticky.
- The review text is `sha256 <digest>`, a blank line, `git log -p -1 -- workflow.rb` run in `workflow.rb`'s directory, then `uncommitted changes:` and `git diff HEAD -- workflow.rb` when the file differs from HEAD, since the digest is of the file on disk, not of the commit. Without a commit that changed it (or outside a repository) it says `no commit has changed workflow.rb`, and the note is `trusted from wf tui (no commit)`.
- The trust pager is `App::Pager` with a `trust:` offer (`App::TrustIt`, the digest and the note), back to the inbox. `t` in any other pager does nothing. Its help line is `up/down scroll  space/pgdn page  t trust  esc back  q quit`.
- When `workflow.rb` is gone by the time `t` is pressed, the pager closes with `workflow.rb is gone; nothing was trusted`.

## Cycle tui-v2 05 (start a run)

- `Wf::Tui::StartRun` holds both halves: `workflows(path, trust)` loads `workflow.rb` with `Loader.load_file`, as `wf run` does (names in file order; untrusted; or the `DSL::Error` text), and `call` binds the adapter and launches the run. The CLI passes both to the TUI as lambdas, with its `@cwd`, `@env`, trust store and adapter (herdr unless injected), so the TUI starts runs where `wf run` in that directory would.
- The start form is `App::Form` with `kind: :start`: the workflows are its exits, under `workflow:`, and it is titled `new run`. It has no run or step. With no workflows (a load error), ctrl-s keeps the form's message and starts nothing.
- The command is `'<CLI::BIN_DIR>/wf' run '<workflow>' '<request>'`, single-quoted for /bin/sh, so quotes, `$`, backticks and newlines in the request reach `wf run` as one argument. A test runs it through `/bin/sh -c` with a stub `wf`, and a manual check against a real herdr (0.9.1 server) opened the tab, the stub got the request intact, and the tab stayed open after the command exited (herdr's `pane run` types into the tab's shell).
- The launched tab gets only `PATH`, `WF_STATE_DIR`, `XDG_STATE_HOME` and `HERDR_BIN_PATH` from the TUI's env (the adapter carries `PATH` on the command line). That is what the runner needs to find the same state directory, trust records and owner key; agent variables such as `WF_ROLE` are never passed.
- Without herdr (`bind!` fails), the message is the slice's two lines, then herdr's own reason in parentheses, since `bind!` also fails when herdr runs but no workspace has this repo, where "not running" alone would mislead. The command to paste starts with `cd '<dir>' &&`. A `launch` failure after binding is the form's message, ending `wf: no run was started.`
- The help lines gain `n new run` on the inbox (both variants) and the runs list; the longest, the blocked-entry one, is 71 columns.

## Cycle tui-v2 06 (herdr)

- `Adapter#notify(title:, body:)` (behind `:notify`, which herdr now lists) and `Adapter#focus(tab_id)` are new; herdr runs `herdr notification show <title> --body <body> --sound request` and `herdr tab focus <tab_id>`, neither needing `bind!`. The fake adapter records both (`notifications`, `focused`).
- `Tui::Notifier` lives in the loop, since it does I/O. It remembers every (run, kind, step) it has seen, from the first successful poll on, and notifies only the new ones. Seen ids are never forgotten, so an entry that leaves the inbox and comes back does not notify twice. A failed poll is skipped (the App keeps the old entries). A notify that raises `Adapter::Error` is ignored. The body's first line is the question for waiting and asked, and the blocked text for blocked.
- The CLI hands the TUI one herdr adapter (`tui_adapter`), shared by notifications, `g` and `n`'s start.
- `g` uses the selected step row's performer (`Step#by`): a role with a session in the run view gets focused, after the loop checks `tab_exists?`; a human or script step, a step nothing performed, or a role with no session says `no tab for <step>`. `g` on the question row does nothing. A herdr error is the bottom line.
- Checked against the real herdr (0.9.1 server): `notification show` with these flags prints JSON the adapter parses. `tab focus` was not run by hand, since it would move the owner's view.
- Cycle tui-v2 07: the TUI key the owner used most was `r` (the runs list), to keep tabs on runs; the owner says they needed almost no others, as the cycle went smoothly.

## Cycle prompt-shaping 01 (only what is new)

- Decision A1. "New" for a role's session is worked out in the projection: `last_turn` (role → seq of its latest `turn.started`, cleared by that role's `session.opened`), and each `completed` entry now carries its report's `seq` and `role` (the agent role from the author; nil for an owner or script result). `State#unseen_by(role)` is every completed step when the session has had no turn (`fresh_for?`), else those with a seq after its last turn, other than its own role's. Neither field is in `to_h`, so no expected projection changed.
- `Runner#earlier_steps(role:)` filters through `unseen_by`; the agent executor passes the session's role and `fresh:` to `Render.turn`, from one projection. With `fresh: true` the section is byte for byte the old one. With `fresh: false` its header is `## Earlier steps (new since your last turn)`, then the not-repeated line, and no `$WF_BASE` line. An empty list still leaves the section out, so a role that loops on its own step alone gets no section at all.
- A reminder turn's `turn.started` counts as the session's latest turn; nothing can complete between a step's first turn and its reminder, so this changes nothing.
- The acceptance harness gains `prompt_excludes`, the counterpart of `prompt_includes`, for AT-9.

## Cycle prompt-shaping 02 (whole results)

- `<n>` is the length of the result as the prompt would show it (stripped of leading and trailing whitespace), the same text the 2000-character limit is checked against, so the header and the limit never disagree. For a script's output that ends in a newline, it is one less than the blob's size.
- The opening is the first 20 lines, then cut to 1,000 characters, with trailing whitespace dropped so the `[wf: ...]` line starts on its own line. Constants: `Render::EARLIER_HEAD_LINES`, `Render::EARLIER_HEAD_CHARS`.

## Cycle prompt-shaping 03 (`shows:`)

- Decision C1. `Result` gains `ref`, the accepted `step.reported`'s event id (`Reported#cause_ref`). `Result#==`, `eql?` and `hash` compare `step`, `exit` and `text` only, so workflows that compare results are unaffected.
- `step ..., shows:` is an agent and owner option; a script refuses it as an unknown option (decision D: a script has `input:`). It is checked when the call runs: an array whose every element is a `Result` whose `ref` is an accepted report in this run's log (a completed step, or the one just left, whose `step.entered` is not recorded yet). Anything else, `nil`s included, is `<file>:<line>: step :<name>: shows: must be a list of results that step returned, got <inspect>`. The `Step` keeps only the refs.
- With `shows:`, the turn lists exactly those reports, in the order given, by slice 02's rules, under `## Earlier steps (chosen for this step)` with the `$WF_BASE` line when there is a worktree. 01's default is not used. `shows: []` leaves the section out. `Render.turn`'s `fresh:` takes `:chosen` for this header.
- An owner step with `shows:` records the prompt `<question>\n` then the section (`Render.owner`); without it the prompt is the question alone, as before.
- A `Result` anywhere in a script's `input:` (nested in hashes and arrays too) is written as `{step, exit, text_path}`, the blob's absolute path. Other values are unchanged.
- A turn with `shows:` still counts as the tab's latest turn (`last_turn`), so a later default turn in that tab is sent only what was reported after it; results the workflow left out of `shows:` (a passing verify, say) are not sent later either. That is what an author who chose `shows:` wants; the default turn's "not repeated" line then means "not sent again", and `wf show $WF_RUN` still lists them all.
- The slice names USAGE; the repo has no USAGE file, so `shows:` is documented in the README only.

## Cycle prompt-shaping 04 (a cycle run that stays small)

- `workflow.rb` only. Each loop keeps `sent_back`, a local set by every `next` to the `Result`s that sent the round back, and `build`/`build_N` is `shows: sent_back`; `review`/`review_N` is `shows: [build]`. A first build is `shows: []`, so it has no `## Earlier steps` and no `$WF_BASE` line (the base line belongs to that section; the env var is still set).
- A blocked review sends back both the review and the owner's `unblock` (dev never saw the reviewer's text). A blocked build sends back only the owner's `unblock`: dev wrote its own question. Likewise `question_N` alone after a blocked `build_N`.
- `rounds_N` `continue` adds the owner's text to whatever sent the round back. A `checkpoint_N` `build` sends back the checkpoint; a `done` that came back behind sends back that `deliver_N`.
- `deliver_iteration` returns the behind `Result` (or nil) instead of true/false, so the caller can show it.
- Owner steps (`unblock`, `approve`, `gate_N`, `undelivered_N`, ...) get no `shows:`: their prompts already quote what they ask about.

## Cycle resume 01 (replay to the open step)

- Decision A1. Only a stale run resumes: its projection says `running` and no process holds its lock. A run that ended is refused with `run <run> ended <cause>; only a stale run can be resumed`, and nothing is written.
- Decision B1. The Ruby that runs is the bound blob (`workflow.bound.digest`), loaded by `Loader.load_source` under the trust check with `display: "workflow.rb"`, so errors still name `workflow.rb:<line>`. `Resume.prepare` (before the lock) does this and every other refusal; `Runner#resume` assumes them and only rebuilds.
- Decision C. The k-th `step` call is checked against the k-th recorded `step.entered` (`Replay#mismatch`): the same name, the same recorded exits (nil for the default and for a script), the same `script` marker when the log has one. A mismatch, a block that ends before the log's last step, and a `halt` before it all end `blocked`/`diverged`, with `step :<called> at workflow.rb:<line>, but the log entered :<recorded> at #<seq>` (a differing exit list or collaborator adds a parenthesis; an early end says `the workflow ended after <n> steps, but the log entered ...`). `diverged` joins `halted` and `step_limit` in `MESSAGE_REASONS`. `limits` runs as Ruby again.
- While replaying, `Runner#projection` folds only the events before the step.entered of the step the next call is answered by (`@cutoff`), so `entries`, `cap!` and `shows:` see what they saw the first time. It is one change in one place. The cutoff ends when the open step starts performing.
- The open step is the last recorded `step.entered`, unless the log entered `done` (then every step is left, and no second `step.entered into done` is written). If an accepted report is already in the log (a script's own, or an agent's, whether or not `turn.ended` was written), that report is the step's result and no executor runs; the next `step.entered` follows. Otherwise it is performed without a second `step.entered`, which 01 allows only when no `turn.started`/`script.started` followed its entry. Both of the other cases are refused until 02 and 03.
- A `turn.ended` a dead runner did not write is not written on its behalf: the projection closes the turn at the next `step.entered`.
- Decision F1. No event shape changed. `wf resume` takes the invocation dir and the repo subdir from its cwd, as `bind` does. With a worktree it checks the recorded path exists and that its main checkout is the cwd's repo (`Git.main_worktree`). The recorded base is the `worktree.created` head; the group id is the recorded `group.opened`, which may be gone with its herdr workspace (a later cycle).
- 01 does not adopt tabs. If the open step is not started but its role's tab (from an earlier step) is in the log, the resumed runner opens a new tab for it, as `session_for` always did when it holds no handle. 02 adopts it.
- The acceptance harness gained `stop_after: {type, <payload key>: value}` in `script.yml`: the harness raises a non-`StandardError` as that event lands (runner events) or on the next clock tick (an agent's report), leaving the log with no `run.ended`, then resumes the run with a new runner over the same store and adapter (`resume_source` swaps the workflow for a divergence test; `resume_after_stop = false` leaves the run stale for `wf resume`). AT-10 uses it. AT-1 to AT-9 pass unchanged.
- Run view: `Header` gains `resumed` (the count of `run.started{cause: resume}`), shown as `resumed:  <n>×`.
- Review fix: a run that died during setup, before its first `step.entered`, is refused (`Resume.check_setup!`, and `check_worktree!` when the workflow declares a worktree but the log has no `worktree.created`) with `start a fresh wf run`: no worktree, an owner not bound, or scripts a pin short (`Runner.pin_files`, shared with `pin_scripts`). Resuming would have run agents in the main checkout or scripts unpinned. Once a step was entered, setup was complete.
- The resume line names the repo subdir when there is one (`(in <subdir>/)`), so a `wf resume` from another directory than `wf run` is visible (decision F1).

## Cycle resume 02 (adopt the open turn)

- An adopted `session.opened` repeats the recorded `role`, `command`, `cwd`, `tab_id`, `pane_id` and `label` of the role's latest `session.opened`, with `adopted: true`. The fold keeps the role's `last_turn` for an adopted one (`adopted: false` or no key still resets it), so a resumed run's `## Earlier steps` stays "new since your last turn". A run that is never resumed writes `adopted: false` as before.
- `Runner#session_for` adopts only in a resumed run (`@resumed`), only when the recorded tab exists (`adapter.tab_exists?`) and its agent runs (`adapter.adopt(handle)` then `alive?`); otherwise it launches a new tab as before. This holds for any role's next step, not only the open one.
- `Adapter#adopt(handle)` is new (a no-op by default). Herdr remembers adopted panes, and `alive?` gives them no start-up grace: a pane showing the shell is not alive. The fake adapter needs nothing; its `close` now also clears the closed tab's queued actions, as a dead agent does nothing more.
- The open turn (`Replay#open_turn`: the last `turn.started` after the open step's entry, whether a `turn.ended` followed, and the first turn number of the current tab's series) goes to `Executors::Agent#call(step, resume:)`. With an adopted tab: no `wait_ready`, no prompt typed. An open turn is watched at its recorded number with the timeout starting from now. An idle agent with nothing accepted reaches `no_result` on the first poll, says `<role> finished while no runner listened; reminding`, and the ordinary reminder follows. A turn that ended `no_result` before the death goes straight to its reminder (or to `blocked no_result` if the retries were used up). Retries are counted as `turn - first + 1 > no_result_retries`, which for a first tab is the old `turn > no_result_retries`.
- With a new tab (the old one gone, or its agent exited): an open old turn is ended `turn.ended{outcome: error, message: "tab lost while no runner ran"}`, and the next turn number starts a full prompt with every earlier result (the new `session.opened{adopted: false}` reset `last_turn`). That turn is the series' `first`, so the loss does not count against `no_result_retries`.
- A report accepted before the death is still taken by `perform_open` with no executor, as in 01.
- 01's refusal now applies only to a started script or owner step (`Resume.agent_turn?`), until 03.
- Harness: `stale_ticks: N` plays N adapter polls between the death and the resume (the agent works while no runner listens; its post is refused as the run is not live), and `before_resume` lets a test close a tab. AT-11 uses `stale_ticks`. AT-1 to AT-10 pass unchanged.

## Cycle resume 03 (open script and owner steps)

- Decision E as built: an open script step (`script.started` with or without `script.ended`, and no accepted report) runs again from the start through the ordinary script executor, with the pins from `script.pinned`. A changed pinned file is refused (`script.refused`, escalate) as at run start. The runner says `step <name>: the runner died while <command> ran; running it again`.
- What a second `bin/deliver` does on a branch it already merged: HEAD equals master after the fast-forward, so it prints `not delivered: nothing to deliver: the branch is master` and exits 2 (escalate), changing nothing (`test_refuses_when_there_is_nothing_to_deliver`). It is not a clean 0 or `behind:`. A run that died after the merge but before the script's `step.reported` therefore resumes into an escalation the owner reads, and the message says why. The cycle's plan said to stop and ask the owner; `wf ask` was sent, and this was built as written (E, run again) in the meantime, with `bin/` untouched. Ending such a run `blocked` (`script_interrupted`) instead would be a one-branch change in `Runner#perform_open`.
- An open owner step: `Executors::Human#call(step, resume:)` writes no second `turn.started` when `Replay#open_turn` says the owner's turn is open, and waits as before. An answer accepted before the death is taken by `perform_open` with no executor, as in 01. A refused stale answer is simply asked again.
- An open question needs no code: the adopted agent's `watch_turn` reads it from the projection.
- `Resume.prepare` no longer refuses for the open step's kind or whether it had started (`Replay#started?`, `agent_turn?` removed).

## Cycle resume 04 (resume from the TUI)

- The confirm step is `App#confirm` (`App::ConfirmResume{run, step, age}`): while it is set, only `y` (sets `App#resume`, the request the loop carries out), `n` and Esc act, and `q` does not quit. Enter on a stale inbox entry or a stale runs-list row asks; in a stale run's view the key is `r`, since Enter there opens a step's result. `v` still opens a stale run's view from the list.
- The loop answers `App::Resumed{text}`: `resuming <run> in tab <id>` or the refusal. The refusals come from `Resume.prepare`, called before the tab is launched (`CLI#tui_resume`), so an ended run, an untrusted bound digest or a wrong key is shown at once, and no tab is opened for it. `StartRun.resume` then launches `<bin>/wf resume <run>` in a tab labelled `wf resume <run>` in the TUI's cwd with the same env as `n`; without herdr it returns the shell command.
- The inbox's stale line is `(no runner holds this run; wf resume <run>)`. The TUI frame's row says `(no runner; wf resume <run>)`, shorter so the command is not cut at 80 columns. Footer helps: `STALE_HELP` (`enter resume`) on a selected stale entry, `RUN_STALE_HELP` (`r resume`) in a stale run's view.


## Cycle hardening-and-promotion (wf agree, fallback:, a review pre-check)

Owner's choices (asked during the build):
- A `fallback:` script decides with a JSON verdict on stdout, `{"exit": "<one of the step's exits>", "text": "..."}`, and exit 0. Exit 2 escalates, its stdout the note. (Offered: the first word of stdout, JSON, a fixed exit-code mapping.)
- `fallback:` is on the script's declaration (`script :precheck, run: ..., fallback: :reviewer`), and a step switches with its `by:`. (Offered: on the declaration, or on the step call.)
- wf passes `commit` and `base` in a script's JSON and records them (`step.commit`), so a replay hands the script the recorded ones and the script reads `git diff base...commit`. (Offered: that, or a scratch clone whose `master` is set to the base.)
- `bin/review-precheck` approves only Markdown that changes no `Status:` line. (Offered: that, the same with a 20-line cap, or any Markdown-only diff.)

Built that way:
- `step.commit{step, at: entered|reported, commit, base}` is a runner event, written only in a run with a worktree. `base` is where the worktree's `base:` resolves now in the main checkout (master, for wf), which is what the reviewer's `git diff master...HEAD` reads from. The projection ignores it. `entered` is noted after `step.entered`, `reported` after an accepted report, before the run moves on. If git cannot answer, nothing is noted and the run goes on.
- A step by a script with `fallback:` has kind `:fallback`. It takes an agent step's options plus `input:`, needs `prompt:`, and offers its exits plus `blocked`. Its `step.entered` has `script: true` (the runner may report for it) and `fallback: "<agent>"`; its exits are recorded as an agent step's are. `Step#runner_reports?` is true for `:script` and `:fallback`, and replay's collaborator check uses it, so changing a step's `by:` between `:reviewer` and `:precheck` makes a resume of an older run diverge.
- Whatever is not a verdict escalates (not JSON, an exit the step does not list, `blocked`, another exit code, a timeout, a changed pin), with a `wf: ...` note naming why. A broken pre-check can only send more work to the reviewer.
- `step.escalated{step, to, note_ref}` records the hand-off. The agent's prompt is the step's prompt, then `<the script's run:> looked first and handed this step to you:` and the note. A resume with the agent's turn open goes straight to the agent, with the note from the log; the script does not run again.
- Who decided comes from the log: `Views::Run::Step#by` is `script <name>` or `<role>, after <name> escalated`, and `Step#decided` (only for a step whose `step.entered` names a `fallback:`) is `<step> <exit> (<by>)`. `wf inbox` adds it as an indented line under the entry, and the TUI's inbox row ends with `[<decided>]`, for the run's latest decided fallback step.
- `wf agree` finds a result's commit from its `step.commit{at: entered}`. For older logs (the pitch's "commit gone" case), the commit is the one in `delivered <branch> to <target> at <sha>` in a later result of the same run, before the step comes round again (after a gate refusal that is `deliver_gate_N`'s line), and the base is the entry before it in `<target>`'s reflog. Against the real logs, every review that names its range in its text (5) matches the inferred one. 45 of 61 replay (the pitch estimated 41; the 4 more are approvals delivered through the owner's gate).
- The candidate runs from the path given (the owner's checkout), not from the replayed commit, with cwd in a scratch worktree (`git worktree add --detach` in a temp dir, removed afterwards), `git clean -fdx` between entries, a scratch `WF_STATE_DIR`, and a 60-second timeout.
- Keys are `<run>/<step>`, with `#2`, `#3`... for a step the run entered again (r-1866's `review_4`). `--accept` is refused for a key that is not a current disagreement, and without a reason. The `.accepted` file sits next to the script, so for `bin/` it is a gate change too.
- The fake adapter gained `{ commit: "<message>" }`: `git add -A` and commit in the tab's cwd.

## Cycle decoupling-core (decoupling, part 1)

Built directly on the `decoupling-core` branch, not through `wf run`, since it changes how wf finds its workflow and state. Choices made while building:
- A project is the git repository wf runs in (`Wf::Project`). Outside one, wf behaves as before: `workflow.rb` and `.wf/` in the directory. The pitch's No Go is about workflows, not about refusing a plain directory, and many tests rely on it.
- The in-repo workflow is looked for in the run directory first (today's rule), then the repository's top level. External: `<workflow_repo>/<owner>/<name>/workflow.rb`, or `<workflow_repo>/<name>/` with no origin. The name is the last two path parts of origin's URL, so `git@host:acme/storefront.git`, `https://host/acme/storefront` and `ssh://git@host:2222/acme/storefront.git` all name `acme/storefront`.
- `~/.config/wf/config.toml` is read by a small parser (`Wf::Config`) that accepts only `key = "string"` and `key = ["string", ...]` with comments, and refuses any other line by number. Only `workflow_repos` is known. No TOML gem: one key did not justify a dependency.
- State root: `WF_STATE_DIR`, then an existing `.wf/` (run directory, then the main checkout's top level, so a run from inside a linked worktree finds it), then `$XDG_STATE_HOME/wf/<owner>/<name>-<8 hex of sha256 of the main checkout's realpath>`, so same-named repositories and clones of one origin never share a root, and linked worktrees of one repository do. Moving or renaming a checkout gives it a new root (its old runs stay in the old one). The name in `<run>@<project>` labels stays the plain name. `Store.default_root` is now `Project#state_root`, so every command, and `wf answer` and `wf reply`, agree.
- Roots are noted for the inbox under `$XDG_STATE_HOME/wf/projects/<sha256 of the root, 16>.json` (`{name, root, checkout}`) when a run starts or resumes. A note is only a pointer. The inbox reads each root in place.
- `project` is a `ProjectInfo` (`name`, `base`, `checkout`, `dir`) on the Definition, passed into `DSL.load`, so it is there at the top level and in the block (`RunContext#project`), and in launch contexts. A resume loads the bound source with the current project's info. Agents and scripts get `WF_PROJECT`, `WF_BASE_BRANCH`, `WF_CHECKOUT`, `WF_WORKFLOW_DIR`, only when known.
- Pins: an absolute path in a script's `run:` string is pinned when it is under `project.dir`; pins are checked with `File.expand_path(path, cwd)`, so absolute and relative both work.
- Inputs: `--input name=value` before the request (`--input=name=value` too), names `[a-z][a-z0-9_]*`, each once; a bad one is exit 64 and no run. On `run.started` as `inputs` only when non-empty, so runs without inputs write exactly what they wrote before (the AT rule). The workflow reads `inputs[:name]` (symbol keys, string values); scripts get `inputs` in their JSON only when non-empty; launch contexts carry them. The TUI's start form takes leading `--input name=value` lines of the request (`RunInputs.parse_text`) and passes them as flags.
- Required inputs (after doors' first `update` run, started from the TUI with `918` as the request and halted at once for want of `pr`): `workflow :name, inputs: [:pr] do` declares the inputs a workflow needs. Every declared input is required, and undeclared ones are still accepted, so no workflow changes until it declares some; optional inputs wait for a workflow that needs one. `wf run` checks before claiming a run (exit 64, no run, no worktree). The start form shows a field per declared input of the picked workflow (up/down/enter move between them, values kept by name across workflows), refuses a blank one, and sends them as leading `--input` lines, so `StartRun` is unchanged.
- Migrations (0.3.0): `skill/wf-migrate/<version>.md` says what changed for workflows in that version; `wf migrate <from> <to>` puts the steps in (from, to] under `skill/wf-migrate/SKILL.md` as one skill for any agent. Forward only; a `to` past this wf is refused, because an older wf cannot know a newer one's steps. A version that changes nothing for workflows has no file, and a range with none says there is nothing to change.
- Pins (0.3.0): `wf_version "<version>"` in workflow.rb is the migration's mark. It takes a string literal at the top level, so `Migrate.pin` reads it with Prism without running the workflow (an untrusted one, just edited, still has one). A pin newer than this wf is a load error. An older pin with steps since is a warning on `wf run`, a note in `wf where` and on the TUI's top line (after the untrusted note, polled as trust is), never a refusal, so upgrading wf never stops a project's runs. No pin is not a warning; `wf where` says how to add one. `wf migrate` with no versions goes from the pin to this wf.
- A callable `worktree base:` is called once, in bind, before any event, with `BaseContext{inputs, project, repo_root}`. An error or a non-string is a refusal (exit 1, no events). The returned ref is `worktree.created`'s `base`, and `step.commit`'s `base` re-resolves that recorded ref (`Workspace#base_ref`), never the callable.
- Trust bundles: `Wf::Bundle` reads the workflow and, depth first, every `require_relative "<literal>"` (found with Prism, anywhere in the file), before anything is evaluated. A non-literal argument or a missing file is a DSL error naming the line. One file: its bytes, so its digest is unchanged. More: `# wf bundle 1\n` and JSON `{files: [{path, source}]}`, workflow first, paths relative to the workflow's directory (lexical, `Pathname#cleanpath`). That is the bound blob, and `Loader.load_source` takes either form. `require_relative` at the top level evaluates the bundled source with `instance_eval` on the DSL object, once, so helpers share constants and DSL calls with the workflow; in the workflow block it is refused. `Kernel#load` and `require` are not covered.
- One inbox: `Wf::Stores` reads every noted root as one store. The current project's runs keep their ids; another's are `<run>@<project>` (`#2` when two roots share a name). Reads route by the id; blobs are found in whichever root has them; writes go only through `Stores#route`, used by `Tui.submit`, the TUI's clean and resume. `wf answer --run`, `wf reply --run`, `wf dismiss`, `wf show`/`status`/`events` and `wf resume` take `<run>@<project>` (`Stores.locate`; a plain id never reads other roots). `run.started` records `dir`, the invocation directory; a resume of a qualified run (CLI or TUI) runs with `WF_STATE_DIR` set to the run's root, from that `dir`, refused if it is gone; older runs without `dir` fall back to the noted checkout, and with no checkout the resume is refused rather than run from the TUI's directory. `wf answer` and `wf reply` without `--run` stay per project.
- `agent_unseen`: with a status-capable mux, an agent whose status stays unknown through `UNKNOWN_READY_GRACE` used to count as ready, and its turns then ran until `turn_timeout` (30 minutes by default). Now the run ends blocked, `agent_unseen`, before its first `turn.started`, with a message naming the agent and its command, unless the workflow chose a turn timeout (`limits turn_timeout:` or the step's), which also silences the old warning. The smoke test's stub agent sets one.
- pi needed no core change: herdr's pi integration reports idle and busy, and `herdr agent prompt` delivers. First real turn: r-c3d0, in a scratch repository (idle, prompt, busy, `wf done`, idle).
- `bin/install` (Ruby, run by the Ruby to pin): `gem build`, `gem install --install-dir <WF_PREFIX>/versions/<version>-<commit>[+dirty]` with every `BUNDLE*`, `RUBYGEMS_*`, `RUBYOPT` and `RUBYLIB` cleared, a `BUILD` file in the gem directory, a shim at `<WF_PREFIX>/bin/wf` that saves what it overrides as `WF_OUTER_<name>` (`Wf::SHIM_VARS`), clears the same, sets `GEM_HOME`/`GEM_PATH` and `WF_BIN_DIR`, and execs the pinned Ruby; `exe/wf` restores the saved values once RubyGems has loaded, so scripts get the project's Ruby environment (the first real run, r-8910, failed on `rake` without this). `skill/` counts toward `+dirty`. wf needs Ruby 3.3 or later (prism is a default gem from 3.3), and a symlink at `<WF_LINK_DIR>/wf`. `CLI#bin_dir` is `WF_BIN_DIR` when set, so agents, scripts and the TUI's tabs run the installed wf. VERSION is 0.2.0. A TUI started from the installed wf does not see a newer install as "changed on disk" (each install is a new directory).
- `wf skill` reads `skill/wf-onboard/SKILL.md` (shipped in the gem) with `{{version}}` filled in. `wf skill install` writes it to `$CLAUDE_CONFIG_DIR/skills/wf-onboard/SKILL.md`, default `~/.claude/skills`.
- After `/code-review` of the branch: a malformed `config.toml` is one line and exit 1 for every command (`CLI#call` rescues `Config::Error`). An absolute `require_relative` is refused at scan time, and helpers are found with `File.absolute_path` (as `require_relative` does, no `~` expansion), so the scan and the load always agree. An error raised in a helper names the helper's bundle key and line (`lib/ship.rb:4`), in declarations, step calls and run-time errors (`Definition#files`). The `agent_unseen` message cuts only a long launch command, never the advice.

## Cycle decoupling-onboard (decoupling, part 2)

Owner's choices (asked through wf-onboard's questions): a small game (SDL3/CMake, not Qt) as the small app, its workflow in its repository, pi reviewing; a Rails app as the client, its workflow in `~/dev/client-workflows`, PRs on its GitHub allowed; images built with the `the client's local` buildx builder, which reaches the client's proxy registry (not stand-in images when a build fails).

Core changes Part 2 needed, and which workflow needed them:
- `DSL.load` and a helper's `require_relative` evaluated source with string `instance_eval` inside methods with named locals, and string eval sees its caller's locals: `project` in a workflow was `DSL.load`'s `project:` argument, nil when none was given, instead of the DSL's `project` (`NO_PROJECT`), and `source`, `path`, `digest`, `top`, a helper's `key` and `from` were the loader's. Found when the game's workflow (`worktree base: project.base`) failed under the acceptance harness, which loads without a project. Every real caller passes one, so no run was affected. Both now go through `TopLevel#evaluate(*)`, private, with anonymous arguments.

Not core (kept in the workflows): per-run compose clusters, content-keyed images, teardown before every halt, PR delivery and checks, and the PR-feedback base. `cycles/decoupling-onboard/00-overview.md` lists what the workflows share, for the plugins cycle.

## Cycle daemon (the wf daemon)

A run lasts as long as its work does: one daemon per user holds runs started with `--background`, recovers the ones it held after a crash, and stops for maintenance by pausing every live run on the machine at a step boundary (`pitches/daemon.md`). The settled decisions are D1 to D12 in `cycles/daemon/00-overview.md`; each slice's file (`cycles/daemon/NN-*.md`) records the smaller choices made while building it. What a reader of the code needs:

- **The daemon never runs a workflow** (D1). It spawns `wf run` or `wf resume` as a child, in the run's directory, leading its own process group, its output appended to `<d>/logs/<key>.log`; the child is the ordinary CLI and holds the run's lock as a terminal would. A new run's id is picked by the daemon and passed as `WF_DAEMON_RUN` (a taken id fails the child with `run id <id> is already taken`). The child's env is exactly the daemon's minus agent-only `WF_*` and `WF_DAEMON_RUN`, plus the request's `Daemon::ENV_KEYS` subset, plus `WF_STATE_DIR` (`unsetenv_others`). Tests run `test/fixtures/wf-daemon-child` (wf with the fake adapter) as `wf_argv`.
- **State lives in `<d>` = `$XDG_STATE_HOME/wf/daemon/`** (D2), spelled only in `Daemon::Paths`: `daemon.lock` (held for the daemon's life, holding its pid), `daemon.json`, `daemon.sock`, `daemon.log`, the registry `held/<key>.json` (one atomically written file per held run, `<key>` = 16 hex of sha256(root) + `-` + run), `stop.json`, and `stopping.lock` (held shared by each `wf daemon stop` while it waits on runs, so `wf daemon start` refuses to clear the request then, with or without a daemon).
- **The registry and the pid table are `Daemon::Children`** (05), under one Mutex: `reserve`, `launch` (put the entry, spawn, record the pid, wait up to 30 s for a new `run.started`; every way a launch ends clears it from the launches under way), `reap` (each tick), `release`, `count`. Children are waited for by pid, never `wait2(-1)`, which would take Open3's. An exited child's entry goes when its run is no longer `running` (ended, paused) or another process holds it; a `running` run nobody holds keeps it, for recovery. An earlier daemon's child is watched through `Store#live?`. ([05](cycles/daemon/05-a-run-starts-in-the-background.md))
- **A launch whose child exits before `run.started`** puts the registry back as it was and answers `{ok: false, refused: true, error}`, the error being the child's last non-empty line of its own output (read from the log's size at the spawn), passing over `usage:` lines, so a missing input is answered with the line naming it. A launch without `run.started` in 30 s is not a refusal either: its child's process group is stopped (SIGTERM, then SIGKILL after `Kill::GRACE`) and the registry put back as it was, so the answer's "did not start" stays true.
- **The control channel** (D3, 01) is one JSON object each way per connection on `daemon.sock`, ops one file each under `lib/wf/daemon/ops/` (`status`, `start`, `resume`, `stop`); every answer has `ok`, a refusal one `error` line. `Client.request(env, hash, timeout: 60)` raises `Down` when it can't connect, gets no answer in time, or the answer isn't JSON; `Client.running?` is "the lock is held and `status` answers within 2 s". While stopping, `Server#answer` refuses `start` and `resume` itself.
- **New events** (D4), all runner-authored and unsigned, so a run never paused or recovered writes what it wrote before: `run.paused{by, why, stop, waiting}`, `run.resumed{by, paused_seq}`, `run.recovered{by, step, kind, rerun, last_event_at}`, `run.not_resumed{by, cause: recover|restart, reason}`. The projection's `:paused` is not `running?`, so a paused run is never stale; `run.started` clears `paused` and `not_resumed`. Views show them with local times ([02](cycles/daemon/02-paused-runs-show-in-the-inbox.md)).
- **Pausing** (D5, 06): every CLI runner reads `<d>/stop.json` through `Runner.new(stop_check:)` (`Daemon::StopFlag#request`; nil, the default, never stops; a request from another boot is ignored). Nothing new starts while it is set; at a step boundary (before `cap!` and `enter`; `enter(DONE)` is not one) the run appends `run.paused` and exits 75; an owner step, or an agent's unanswered question, pauses in place with `waiting` set. A stop file, not a signal: a signal can't reach a runner blocked in a script without cutting the step. `Resume.prepare` takes a paused run as well as a stale one. ([06](cycles/daemon/06-a-run-pauses-at-a-step-boundary.md))
- **Stopping** (09): `Daemon::Stopping.begin` reads `status` (for `held`), writes the flag, sends `stop`; `#wait` watches every live run on the machine (`Stores.machine`), reprints a run's line when its outcome changes, and returns the exit code. The daemon exits once a stop is asked for and `#drained?`: no child left (`Children#count`) and recovery settled. `--now` is `timeout: 0`; `Daemon::Kill.run` SIGSTOPs the runner, SIGTERMs its script groups, SIGKILLs the runner, then SIGKILLs groups still there after 5 s, writing nothing: the run is stale, and a daemon child's entry is kept for recovery. SIGTERM to the daemon is an unexpected stop: it exits at once and leaves its children. ([09](cycles/daemon/09-daemon-stop-pauses-every-run.md))
- **Recovery** (D7, 08): at boot, before serving, the registry sweep drops ended and paused entries, leaves live ones to the reaper, and collects running runs nobody holds; then, in a thread, it resumes each candidate in turn through the `resume` op with `wf resume <run> --recover`, which appends `run.recovered` before `run.started`, or records a refusal as `run.not_resumed` (`Recovery.not_resumed!`). Candidates whose workflow has no agent go first and never wait for herdr (`Bundle#calls?(:agent)` on the bound source, read with Prism, not evaluated; an unreadable log counts as needing herdr), and `Runner#rebuild` binds the mux only for a workflow with an agent, so they resume while herdr is down. Then, if a candidate needs herdr, recovery waits for its server (herdr not installed, `Adapter::Missing`, means `"unknown"` and recovery goes on; an answer wf can't read is `"unreachable"` at once), polling each second for at most `Recovery::HERDR_WAIT` (300 s, `Daemon.new(herdr_wait:)` in tests): long enough for a herdr service started at boot, short of hanging forever on one that never starts. Still down then, `status` answers `"herdr": "unreachable"` and each run needing herdr is held: not resumed, one `run.not_resumed` naming the wait and `wf resume <run> --background`, its entry kept for the next start. Nothing outside the registry is recovered. A stop ends recovery between candidates; those not reached keep their entries. A refused recovery is recorded once and its entry dropped, leaving the run stale for the owner to `wf resume --background` or clean; it is kept when herdr is the cause (the machine's trouble, not the run's: a run that needs herdr while it is not up, but with herdr not installed only a refusal that names herdr, so a run's own refusal is not retried on every start) or a stop is asked for. ([08](cycles/daemon/08-the-daemon-recovers-its-runs.md))
- **`status`'s herdr** is `waiting` while recovery waits for herdr; otherwise `Daemon::HerdrProbe` answers what herdr is now: `up`, `unreachable` (no answer, an unreadable one, or none within 1 s), or `not installed`. Its probe calls the same `herdr_up` in its own thread, recovery's polls go through it too (`#observing`), and an answer is kept 5 s (`Daemon.new(herdr_ttl:)`), so the status `Client.running?` sends stays fast and a herdr up after recovery gave up reads `up`. Recovery's own state (`"unknown"` not asked or missing, `"unreachable"` after the wait), which decides holding, is unchanged. Tests never ask the machine's herdr: `test_helper` gives `Daemon.new` a default probe that finds herdr missing, and spawned daemons get a `HERDR_BIN_PATH` with no herdr.
- **Adoption after a restore** (D7, 04): `Adapter#await_agent(handle, command:, grace:)` answers `:back` or `:lost`; herdr's polls the pane's foreground processes for the agent the log launched (by name or `argv[0]`'s basename) for up to `RESTORE_GRACE` (15 s). `Runner#adopt_session` uses it on every resume. `server_up?` is false on a failed herdr call and raises only when herdr is missing or answers what wf can't read. ([04](cycles/daemon/04-a-resume-waits-for-a-restored-agent.md))
- **Config** (D8, 03): `Config` reads `[section]` headers; `[daemon] stop_timeout` (`"none"` or `<n>s|m|h`) through `Config.duration`, the one parser, also for `--timeout`. ([03](cycles/daemon/03-config-reads-a-daemon-section.md))
- **The service** (D9, 07): a systemd user unit with `KillMode=control-group`, `After=herdr.service`, the installer's PATH, and linger; every systemctl and loginctl call goes through an injectable runner. A daemon already running without systemd gets `enable` without `--now`, so systemd doesn't start a second one. ([07](cycles/daemon/07-the-daemon-installs-as-a-user-service.md))
- **`wf daemon <sub>`** (D10) dispatches to `Daemon::Commands::<Name>`, one file each, and works outside any project (`Stores.machine`). `wf daemon start` clears the stop request first; `wf daemon resume <run>|--all` and restart share `Commands::Resume`'s class methods ([10](cycles/daemon/10-paused-runs-resume-in-the-daemon.md)). Restart compares versions from `daemon.json` (`Daemon::Version`; an old daemon can't know a newer wf), starts nothing when the stop exits non-zero, and records `run.not_resumed{cause: restart}` for a run the new wf can't carry on (a DSL error, a pin behind) ([11](cycles/daemon/11-the-daemon-restarts-onto-a-new-version.md)).
- **A wf is its version and its build** (after 11, found on a real machine): two bin/install builds of one version differ only in BUILD's label, so `Daemon::Version` compares the label in daemon.json's `version_line` (the install time left out) with `Wf.build`, and status, restart and the TUI name it (`wf 0.3.0 (56140f1)`); only the version is compared when either side has none (a checkout, a daemon.json from before `version_line`).
- **`--background`** (05): `wf run` runs all its own checks (trust, workflow, inputs) before sending `start`; `wf resume` runs `Resume.target` and `Resume.prepare`'s checks before `resume`, and the op refuses a run its own child holds. `--recover` is read only on plain `wf resume <run>`, the path the daemon spawns.
- **The TUI** (D11): `n` and `y` go to the daemon when `Client.running?` says so, else a herdr tab as before; once the daemon was chosen there is no fallback to a tab, since it may have started the run ([12](cycles/daemon/12-the-tui-starts-and-resumes-through-the-daemon.md)). The start form checks declared inputs, but `StartRun.via_daemon` sends what it is given, so the child's refusal is the answer when the form is out of date. Paused runs resume with Enter then `y`; `S` begins a stop without waiting; the top line shows the stop and a daemon on another version ([13](cycles/daemon/13-the-tui-pauses-resumes-and-stops.md)).
- **A mux that goes away under a run leaves it for recovery** (15's finding). herdr's `server_unavailable` ("server is shutting down") and `server_not_running` (no socket, nothing listening), and a herdr call cut by a signal, raise `Adapter::Unavailable` (an `Adapter::Error`; `server_up?` answers false to it). Under a step the runner turns it into `Runner::Gone`, which the workflow's Ruby can't rescue, writes nothing, says `wf: herdr went away (...); run <run> left for recovery (wf resume <run>)` and exits 69 (`Runner::LEFT_RC`, EX_UNAVAILABLE; 75 stays the pause's): the run is stale, as after a crash, and a daemon child's entry is kept. Any other herdr error still ends the run in error. SIGTERM and SIGHUP already unwind past the runner's rescues (only SIGINT is `Interrupt`, which ends the run `interrupted`), so a shutdown's signals leave runs stale too; `test/runner_signal_test.rb` holds that. `e2e/reboot-sim/checks/clean-reboot.sh` plays it: herdr's service stopped first, then `systemctl reboot` with no `wf daemon stop`.

Choices from slice 01 (the skeleton; it has no Decisions section of its own):
- `Views::Daemon.run_line(run, state, events, now:, held:)` takes the run's log as well as its projection: the script's command and age, and the last `run.paused`, come from the log. A run the daemon holds prints no `in a terminal`; a pause with `waiting` adds `, waiting on the owner`.
- The status block's daemon line names the pid: `daemon    running since 09:12 (wf 0.4.0, pid 41822)`, `HH:MM` on the same local day, else `YYYY-MM-DD HH:MM`. Runs are listed live first, then paused, newest first; a run whose log can't be read is left out.
- `daemon.lock` holds the daemon's pid, so a second daemon names the first without reading `daemon.json`, whose `bin` is the first word of `wf_argv`.
- `Daemon.new(signals:)` names the signals that stop it (TERM and INT by default; tests pass none and call `#stop`, which writes to a pipe the serve loop selects on). A request that isn't one JSON object is refused with `bad request: not one JSON object on a line`; an op that raises answers `<op>: <message>`.
- `wf daemon` with no subcommand prints the usage block (`Daemon::Command::USAGE`, appended to `CLI::USAGE`) and exits 64; a name without a command file says `not built yet`. `Daemon::Command.new` takes `run:` (the systemctl runner) and `wait:` (how long `start` waits, 10 s). A detached daemon runs from `<d>` with stdin from `/dev/null`. `Daemon::Paths.new` touches nothing; `#prepare!` makes the directory and refuses a socket path over the unix limit.
