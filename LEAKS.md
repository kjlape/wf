# LEAKS

These are changes to the core (store, projection, runner loop, event types) that I needed but the brief did not specify.

## 1. The projection needs the workflow definition (retired in iteration 5, item 15)

- **What I needed:** `fold(events, definition)` instead of `fold(events)`. The authority rule ("the author's role is the step's `by:` role") and the exit vocabulary live in the definition, not the log. Nothing in the specified payloads says which role performs a step.
- **Why the brief did not cover it:** §6.4 calls the projection a pure function of events. §6.3 requires a check that needs the definition.
- **Cost later:** low. Every reader must load the bound definition first: the runner, `wf post`, `wf status`, and later replays. This is why item 2 exists. It stays pure: the definition is data, and no IO happens.

## 2. The bound workflow source is stored as a blob (no longer read, iteration 5, item 15)

- **What I needed:** the runner writes `workflow.rb`'s bytes to `blobs/<digest>` at bind. The write path (a separate process) has to know the current step's exits and role. Re-reading `./workflow.rb` would be wrong, because the agent may have edited it.
- **Why the brief did not cover it:** §8.1 says the CLI dry-runs through the projection, but not where the CLI gets the definition.
- **Cost later:** none. It matches seam 6 (recorded resolution) and lets replays reconstruct the exact definition. One consequence: loading re-checks trust, so the runner and the agent must share the user-level trust dir.
- **Addendum (cycle resume 01):** `wf resume` now reads it: the resumed Ruby is this blob, loaded under the same trust check (decision B1).

## 3. Projection state carries turn bookkeeping

- **What I needed:** internal fields `turn`, `turn_open` and `report`, beyond the §6.4 shape. These are needed for "a result was already accepted for this turn" and "no turn is open". `to_h` still returns exactly the §6.4 keys.
- **Why the brief did not cover it:** §8.1 lists the check, but §6.4 lists no field to support it.
- **Cost later:** none. Rounds (iteration 6) will extend the same state.

## 4. `WF_STEP` goes stale when a role's session is reused (fixed in iteration 5, option (a))

- **What I needed:** nothing yet. A single-step workflow never hits this. But "one tab per role per run" (§3.10) and "`WF_STEP` in the agent's env at launch" (§5.4 #14) together mean a second step for the same role posts with the old `WF_STEP`. The write path then refuses it with 67. `test/runner_test.rb` pins this as current behavior.
- **Why the brief did not cover it:** iteration 1 has one step. The two rules conflict only from the second same-role step on, which is iteration 5's judged bounce back to `build`.
- **Cost later:** iteration 5 must pick one of these:
  - (a) Drop `WF_STEP` from the contract, and have the CLI post for whatever step the projection says the role is currently performing.
  - (b) Keep a per-session "current step" file that the runner rewrites on `step.entered`.
  - (c) Open a fresh session per step.

  (a) is the smallest and keeps the projection as the judge.

## 5. Runner loop behavior added around adapter status

- **What I needed:**
  - (i) An `unknown`-for-10 s grace at startup, so harnesses herdr does not recognize can run at all. Without it, `unknown` would always end the run `no_ready`.
  - (ii) `turn.ended{outcome: error}` before a `harness_exited` end.
  - (iii) In the herdr adapter, synthesizing a missed busy edge from `state_change_seq`. I found this live: a fast agent went working→idle between polls and the run hung with no turn bound.
- **Why the brief did not cover it:** §9.2 says to use status as the lifecycle signal, but does not say what `unknown` means at startup, or what to do when an edge is missed between polls.
- **Cost later:** low. (iii) is inside the adapter and keeps the interface unchanged. A stall detector or run cap (planned) would make (iii) less critical.

## 6. Launch is not atomic across herdr calls

- **What I needed:** nothing changed, but I note it here. `adapter.launch` is `tab create` followed by `pane run`. If `pane run` fails, a tab exists with no `session.opened` event. I hit this once while developing and closed the tab by hand.
- **Why the brief did not cover it:** the adapter interface has one `launch` call.
- **Cost later:** recovery or adoption (`adopted: true`) work will want either an event before the command starts, or the adapter closing its own tab on a partial failure.
- **Addendum (cycle resume 02):** a resumed run adopts the tab the log's latest `session.opened` names for a role. A tab launched whose `session.opened` was never written (the gap this item describes) is still not adopted: the resumed run opens another, and `wf clean` still reports the stray one.

# Iteration 2

## 7. The projection's public shape gains `worktree`, only when a run has one

- **What I needed:** `to_h` includes `worktree: {path, branch, head}` for runs that have one. A projection should show where its agents work, and `wf status` prints it.
- **Why the brief did not cover it:** §6.4's shape predates worktrees. Adding the key unconditionally would have changed AT-1 to AT-3's expected projections, which need owner agreement.
- **Cost later:** the shape is conditional, so a consumer must treat `worktree` as optional. If worktrees become the default, make the key unconditional (`nil` without one) and update AT-1 to AT-3 with the owner.

## 8. The adapter interface grew `group` and `launch(group:)`

- **What I needed:** a way to place a run's tabs in the herdr workspace opened around its worktree.
- **Why the brief did not cover it:** §10 lists `group` as optional, with no signature.
- **Cost later:** low. `group:` defaults to nil, and adapters without `:group` ignore it. A tmux adapter could map a group to a session.
- **Addendum (cycle multiplexers 06, 07):** it does. tmux's `group` is the run's own session, `wf-<project>-<run>`, and `Adapter#group_each_run?` (true for tmux, false by default) makes the runner ask for one for every run, not only a run with a worktree; `group.opened` then records `mux` beside `group_id`. A resumed run reads its `group.opened` with or without a worktree, and tmux reopens the session under the same name when the recorded id is gone or now names another session.

## 9. The AT harness changed how it compares (no AT file changed)

- **What I needed:** a real git repo in every AT, `TESTDIR` scrubbing inside paths, a general `ANY` sentinel, and an on-disk worktree check.
- **Why the brief did not cover it:** §11.1's normalization had no paths below the test dir and no git.
- **Cost later:** none expected. These loosen nothing: `ANY` still requires a non-null value, and the only previous use (`digest`) behaves as before. AT-1 to AT-3 pass unchanged. They now also run inside a git repo, which they never observe.
- **Addendum (cycle resume 01):** the harness gains `stop_after:` in `script.yml` (stop the runner as an event lands, with no `run.ended`, then resume with a new runner over the same store and adapter) for AT-10. No existing AT is read differently.

## 10. The runner checks the agent's cwd exists before launching

- **What I needed:** a check in `session_for`, plus a matching check in the herdr adapter. The owner's first worktree run started Claude in `$HOME`, because herdr silently replaces a missing `--cwd`.
- **Why the brief did not cover it:** §10's `launch(cwd:)` assumes the multiplexer honours the cwd or fails.
- **Cost later:** none. Every future adapter should do the same post-launch check if its multiplexer can fall back silently (not yet verified for tmux).
- **Addendum (cycle multiplexers 06):** verified: tmux opens a window or session in `$HOME` with exit 0 when `-c` names a missing directory, and `#{pane_start_path}` echoes the asked path anyway (SPIKES.md, tmux). The tmux adapter compares the realpath of `#{pane_current_path}` from `new-window`'s and `new-session`'s `-P -F` output with the asked cwd, and on a mismatch kills what it opened and refuses. The session's first window, reused for the first agent, `cd`s to the cwd with `&&` before anything else is typed.

# Iteration 3

## 11. The authority rule accepts a runner-authored `step.reported`

- **What I needed:** the projection accepts `step.reported` from the runner when it names the current step of a live run and nothing was accepted since that step was entered. A script step's result is observed by the runner (the exit code), not posted by an agent. Seam 1 asks for "the same event contract", so the script step ends on the same event.
- **Why the brief did not cover it:** §6.3 defines acceptance only for agent-authored reports.
- **Cost later:** low. A guard or `requires:` reads `step.reported` regardless of who ran the step, which is what R1→R4 promotion needs. If promotion ATs (iteration 9) want to tell who decided, the author already says it (`runner` vs `agent:…`).

## 12. Step gains `run`; executor dispatch gains `:script`

- **What I needed:** `Step#run`, and `Executors::Script` behind the existing `executor_for` seam. The runner exposes `workspace`, `pins`, `scripts`, `launch_context`, `resolve_value` and `script_env` to executors.
- **Why the brief did not cover it:** this is the seam it planned. Noted only because `Step` is a core struct.
- **Cost later:** none. `fallback:` (R3) will be another option on the same step, plus an edge from `escalate` to an agent.

# Iteration 4

## 13. `Render.turn` gains an `## Earlier steps` section, and the agent env gains `WF_BASE` (decision A(a))

- **What I needed:** a reviewer launched as a fresh process has no way to see what build did. The owner chose A(a). `Render.turn(request:, step:, earlier:, base:)` now renders, between the request and the task, each completed step's name, exit and result text, oldest first. Text over 2000 characters is cut, and the prompt then gives the blob's path for the full text. When the run has a worktree, the section also names the base commit, and the agent env carries `WF_BASE` (the `worktree.created` head). The section is omitted when no step has completed yet, so a first step's prompt is unchanged.
- **Why the brief did not cover it:** §9.4's template has only the request, the task and the contract. Seam 4 (step inputs) is a later iteration.
- **Cost later:** low. The history comes from the log, never from runner memory. A new internal projection field, `completed` (item 14), lists the accepted `step.reported` of each step the run has left. Declared `inputs:` can later filter that same list, or deliver it as files, without changing the event shape. Script steps' results show up too, so a reviewer sees `verify`'s test output.
- **Addendum (cycle prompt-shaping 01, decision A1):** a reused session is no longer sent what its tab already holds. A session that has had a turn (a `turn.started` after its role's latest `session.opened`) gets only the results accepted since that turn started, minus the ones its own role reported, under `## Earlier steps (new since your last turn)` and the line `Results you were shown before are not repeated; wf show $WF_RUN lists them all.` The `$WF_BASE` line is left out there, since the tab already has it. A new tab, or a replaced one, still gets every result under `## Earlier steps`, byte for byte as before. Why: dev and the reviewer keep one tab per run, so in r-2d68 dev's seventh prompt (23 KB) repeated six slices of results, and the cost grew with the square of the run. It is worked out from the log (item 14's `completed` entries now carry the report's `seq` and `role`, and the projection keeps each role's latest turn seq), so a resumed run gives the same answer. AT-9 covers it.
- **Addendum (cycle prompt-shaping 02, decision B1):** a result over 2000 characters is no longer cut at 2000 with the path at the end, where the agent read the cut text as the whole (r-2d68's `review_5`, 2,148 characters, lost its last lines). Its header now says `(<exit>, <n> characters; read the file)`, the prompt shows only its opening (the first 20 lines, at most 1,000 characters), and one line names the blob's absolute path: `[wf: <n> characters in all; read the whole result: <path>]`. A result at or under the limit is shown whole, as before.

## 14. Projection state carries `completed` (bookkeeping only)

- **What I needed:** on a runner `step.entered` whose `from` is the step of the current accepted report, the projection appends that report (`step`, `exit`, `text_ref`, `id`) to `completed`. Like item 3's fields, `to_h` leaves it out, so no AT's expected projection changed.
- **Why the brief did not cover it:** §6.4 has no history, because one step needed none.
- **Cost later:** none expected. Iteration 5's bounce appends a second `build` entry, which is what a re-entered build should see.

## Still open from iteration 1

- Item 4, the stale `WF_STEP` on session reuse, is unchanged. Iteration 4 does not trigger it, because review is a different role with its own session and its own `WF_STEP`. The owner agreed with option (a) (decision D), to be built in iteration 5.

# Iteration 5

Item 4 is fixed: `WF_STEP` is gone and a post is for the run's current step.

This iteration replaced parts of the brief, on the owner's direction (see `ITERATION-5.md`):
- Seam 2 (transitions as an edge table), and the `Edge` struct with it.
- The `on`/`requires:`/`judge` shapes of §5.1 and §12.
- The reachability and path-to-end checks of §5.3.
- The §13 roadmap order: owner answers (the old iteration 7) came now, and the TUI follows in iteration 6.

## 15. The fold takes no definition, and authority reads only the log (retires items 1 and 2)

- **What I needed:** `fold(events, verified:)`. The reporting role is the open turn's `turn.started.role`; the exits are `step.entered.exits` (recorded only when not `[done, blocked]`). The projection state gains `turn_role`, `exits` and `principals` (bookkeeping; `to_h` is unchanged). The write path, `wf answer` and `wf status` no longer load the workflow, so `Loader.load_bound` is gone. The bound source is still stored as a blob at bind (recorded resolution), though nothing reads it now.
- **Why the brief did not cover it:** the brief's authority rule assumed a static step-to-role table, which a run-time Ruby block does not have.
- **Cost later:** none expected. Replays and a native app need only the log, plus a verifier for owner events.

## 16. The workflow block runs at run time; a step's errors surface when it runs

- **What I needed:** `Workflow` holds the unevaluated block, and `RunContext#step` validates and performs each call. `Step` is built per call and carries `exits` (offered) and `handled` (what Ruby asked for). `Runner#perform` replaced `drive` and the edge lookup. `Reported` gained `text_ref`, so `step` can return the text.
- **Why the brief did not cover it:** §5 assumed a definition-time graph.
- **Cost later:** the owner accepted that a typo in a later step's call is found only when the run gets there. Resuming a run after the runner dies (out of scope) would need the block to branch only on step results and the run context, never on the wall clock or external state. This is documented, not enforced (decision D).
- **Addendum (cycle resume 01):** `wf resume` now runs the block again against the log. The rule is checked by step name, recorded exits and script marker, per call: a run whose Ruby asks for something else ends `blocked`/`diverged`. A different prompt, or a branch on the clock, still goes unnoticed until the step it changes is performed live (the replayed steps send no prompt again).

## 17. Owner events carry `key_id` and `sig` in the envelope, and `Store#append` takes a signer

- **What I needed:** the signature has to cover `seq`, which exists only under the append lock, so `append(..., signer:)` signs there. `Wf::Signatures` (OpenSSL) verifies outside the fold, keeping §3.14's plain-Ruby projection.
- **Why the brief did not cover it:** §6.1 has no signed authors.
- **Cost later:** low. A hardware- or agent-held key changes where `sign` runs, not the event shape. Threat model: this stops confused agents and `wf post` forgeries, and a direct append to the log cannot forge an owner event. It does not stop direct appends in general: runner events are unsigned, so anyone who can write the log can append runner-authored events that move the run (`step.entered`, `run.ended`, a script's `step.reported`). The fold narrows two of those: a runner `step.reported` counts only in a step that `step.entered` marked `script: true`, and only while no turn is open, so it cannot answer an agent's or a human's step (including in the gaps between a retry's turns), and only the first `principal.bound` per role binds a key, so a later one cannot swap in a forger's key (both are recorded as anomalies). Since cycle run-lifecycle 02, the runner also marks every agent and human `step.entered` `script: false`, and the fold never takes a runner `step.reported` in such a step, so the gap before an agent step's first turn is closed for runs recorded since that change. It stays open only for logs recorded before the markers, which matter only if someone replays an old run: a step with no `script` key still takes a runner `step.reported` once a runner `script.started` for it arrives before any turn opens in it, because the fold cannot tell an old unmarked script step from an old agent step. Closing the rest needs a runner key that signs runner events. Nor does this stop a determined agent running as the same Unix user from reading the owner key, unless the harness denies it the key path.

## 18. New event type `principal.bound`, and `turn.started` for a human

- **What I needed:** `principal.bound{role: owner, key_id, public_key}` right after `run.started`, only in workflows that declare a human, so AT-1 to AT-6 are unchanged. A human step reuses `turn.started` and `turn.ended` with `role: owner` and no session.
- **Why the brief did not cover it:** owner answers were a later iteration in §13.
- **Cost later:** a second human (`human:<name>`) needs its own author string and a key per role. `principals` is already keyed by role.

## 19. New event type `run.dismissed`, by the owner, after a run ended

- **What I needed:** `run.dismissed{note_ref}`, owner-signed, appended to a blocked run's own log after its `run.ended` (cycle run-lifecycle 05). The fold sets `dismissed` and leaves `state`, `blocked_reason` and `halt_message` alone; only the inbox reads it. It is the first event written after `run.ended`, and it is written without the run lock, since no runner writes an ended log.
- **Why the brief did not cover it:** the brief has no event after `run.ended`, and no way to say a blocked run has been dealt with.
- **Cost later:** low. A resumed run (roadmap item 7) would append after `run.ended` too; the fold accepts a dismissal only while the run's state is `blocked`, so a later resume and a later block would need a fresh dismissal. Runs whose workflow binds no owner key cannot be dismissed (decision D1).

## 20. A lock file per run, `runs/<run>/lock`, replaces the directory lock (replaces brief rule 6)

- **What I needed:** several live runs in one state directory (cycle parallel-runs 01). A run id is claimed by `Dir.mkdir("runs/<id>")` (atomic; `EEXIST` means take another id), and the runner holds `flock` on `runs/<id>/lock` for the whole run, writing `<pid> <run>` into it. `Store#live?(run)` and `#live_runs` ask that file; `with_run_lock`, `claim`, `live_run` and the no-argument `live?` are gone. `<state>/lock` is still read, never taken: while an older runner holds it, the run it names is live and a new runner refuses to start.
- **Why the brief did not cover it:** the brief's rule 6 (and AT-15 in its table) made runs serial, with one lock on the state directory.
- **Cost later:** low. Lock files stay behind after a run, one per run directory, next to the log `wf clean` already keeps. A claim whose run fails before its first event (outside a repository, no owner key) leaves an empty `runs/<id>/` holding only the lock; `Store#runs` lists only directories with a log, so nothing shows it. Once no pre-change runner can be alive, the `<state>/lock` check can go.

## 21. New event types `question.asked`, `question.answered` and `question.delivered` (cycle ask-the-owner 01)

- **What I needed:** an agent asks the owner without ending its step. `question.asked{step, turn, text_ref}` is agent-authored (`wf ask`), accepted by the rule for an agent's `step.reported` (current step, live, open turn, the turn's role, no result yet), plus a bound owner and no open question. `question.answered{question, text_ref}` is owner-authored and signed (`wf reply`), accepted when verified and naming the open, unanswered question. `question.delivered{question, prompt_ref}` is the runner's: it typed `Render.answer` into the agent's tab, and records that text as `turn.started` records its prompt. The fold gains `question` and `closed_question` (bookkeeping; `to_h` is unchanged). `step.entered` and `run.ended` close the question; a turn ending does not. `WritePath::TYPES` is unchanged: `wf ask` is its own entry, not a `wf post` type.
- **Why the brief did not cover it:** the brief's turn ends only on a result, and only the runner types into a tab, at `turn.started` and after `no_result`.
- **Cost later:** low. An idle edge is no longer always the end of a turn: `Executors::Agent#watch_turn` reads the projection on every poll and waits while a question is open and not yet delivered. One question per run at a time; a delivered one lets the agent ask again in the same step. A script step cannot ask (decision D).

## 22. New event types `cleanup.started` and `cleanup.ended`, and `workflow.bound`'s `cleanup` (cycle mvp-closeout 01)

- **What I needed:** a workflow declares `cleanup :script`, and the runner runs it once the run is over. `cleanup.started{script, command, cwd, input_ref, pins}` and `cleanup.ended{script, ok, rc, signal, timed_out, truncated, stdout_ref, stderr_ref}` (or `{script, ok: false, error}` when nothing ran to an end) are runner-authored, appended after the last step and before `run.ended`. `wf clean` appends the same two, under the run's lock, for a run whose log has no cleanup, so a run's log can grow after `run.ended`. `workflow.bound` carries `cleanup: <script>` when declared. The fold ignores both events; `Executors::Cleanup.finished` reads the log for whether one is due.
- **Why the brief did not cover it:** the brief's runs end with their last step; nothing runs on the way out.
- **Cost later:** low for readers, which ignore it. A daemon that ends runs has to run the cleanup on every way out, as `Runner#finish` does.


## 23. `question.asked` carries the agent's `options`, `question.answered` the owner's `pick` (cycle structured-questions 01, 02)

- **What I needed:** an agent offers the owner choices with `wf ask --option "<label>[: <description>]"`. `question.asked` gains `options: [{label, description}]` (description null when none), inline because 2 to 4 short labels fit the payload cap; the write path refuses a description over `Store::INLINE_CAP` before `Store#append` would. A plain ask writes no `options` key, so its payload is `{step, turn, text_ref}` as before. The fold's `question` gains `options` (`[]` without).
- **Why the brief did not cover it:** the brief has no questions; cycle ask-the-owner's are free text.
- **Cost later:** low. Readers of an old log see no key and fold `[]`.
- **The pick (slice 02):** `wf reply --pick <n|label> [note]` records `question.answered{question, text_ref, pick}`, `pick` the option's own label (resolved from a number or a label in any case by `Actions::Reply`), `text_ref` the note (an empty blob without one). A plain reply writes no `pick` key, so its payload is `{question, text_ref}` as before; "other" is not recorded, only read: a question with options answered without a pick. The fold's `question` gains `pick` (nil without); a pick that names no option of the open question is an anomaly.

## 24. The adapter interface grew `health`, `:restore`, `window_exists?(handle)`, `focus(handle)` and `Handle#run` (cycle multiplexers 01 to 09)

- **What I needed:** a second backend, tmux, with every caller building each run's own adapter through one registry (`Wf::Muxes`). The interface's changes:
  - `Handle` is `(window_id, pane_id, run)`, was `(tab_id, pane_id)`. `run` is optional; tmux checks it against the window's `@wf_run` tag, since tmux ids restart with its server.
  - `tab_exists?(id)` became `window_exists?(handle)`, and `focus` takes a handle. tmux's `focus` answers the attach command when it can't switch the client; herdr's and the fake's answer nil.
  - `health` (was herdr's `server_up?`): the string the daemon's status line shows, `"up"` by default.
  - `:restore`, an optional capability: the multiplexer brings agents back after a reboot by itself. herdr has it, tmux does not, and recovery waits only on a kind that has it.
  - `group_each_run?`, `name`, `window_word` and `unseen_hint`, small methods with defaults (false, the class's name, `tab`, nil), so callers word their messages and decide when to group without asking which multiplexer it is.
- **Why the brief did not cover it:** §10's interface had one adapter in mind, and §10.3's tmux mapping was on paper (see the note there).
- **Cost later:** low. `health`, `:restore` and the small methods have defaults in `Adapter`, so a later "no multiplexer" kind is one registry entry that overrides only what it can do. `window_exists?` and `focus`, like `launch` and `close`, still raise `NotImplementedError` until an adapter defines them.

## 25. `question.answered` carries an optional `via` (cycle inbox-hooks 04)

- **What I needed:** an answer given through a hook (a GitHub issue, a Fizzy card) says which hook and which remote person gave it. `question.answered` gains `via: {hook, author, url}` (strings; `url` null when the hook gave none), inline and capped at `Store::INLINE_CAP` a field by `Actions::Reply`, which takes it as `via:` and refuses one without a hook or an author. The owner key signs it with the rest of the answer, on the remote author's behalf, once the hook's whitelist has accepted them; `Signatures` is unchanged, since a signature covers the whole payload. A reply in wf (`wf reply`, the TUI) writes no `via` key, so its payload is `{question, text_ref[, pick]}` as before. The fold's `question` gains `via` (nil without); a `via` that is not a hash, or has no `hook` or `author`, is an anomaly. `wf show`, `wf status` and the TUI print `via github (octocat)`; how the agent receives the answer is unchanged.
- **Why the brief did not cover it:** no answer came from anywhere but the owner's own terminal.
- **Cost later:** low. Readers of an old log see no key and fold nil. Principals (Next #2) will want to replace "the owner signs for a whitelisted remote" with the remote principal's own signature, and then `via` says only where the answer was given.

## 26. `step.reported` carries an optional `via` (cycle trust-and-step-hooks 03)

- **What I needed:** an owner step answered through a hook says which hook and which remote person answered it, as §25 does for questions. The owner's `step.reported` gains the same `via: {hook, author, url}`, checked and capped alike (`Actions::Via`), taken by `Actions::Answer` as `via:` and signed with the rest of the answer. An answer in wf (`wf answer`, the TUI) writes no `via` key, so its payload is `{step, exit, text_ref}` as before. The fold's `report` and `completed` entries gain `via` only when the answer has one; an owner's report whose `via` is not a hook and an author is an anomaly, and an agent's or the runner's `via` is ignored. The step's row in `wf show` and the TUI prints `via github (octocat)` beside its exit.
- **Why the brief did not cover it:** an owner step was answered only from the owner's own terminal.
- **Cost later:** low. Readers of an old log see no key; an older wf ignores it. As in §25, the owner signs for a whitelisted remote until principals replace that.

## 27. A whitelisted remote login can run code here (cycle trust-and-step-hooks 14)

With a hook that sends `trust`, a 👍 from a login on its whitelist trusts a workflow and starts every run waiting for it, including any added after they read the request; with `steps`, it passes an owner gate. wf checks only the login the service reports. An agent running as the same user with such a login can approve its own request. The owner chose the whitelist alone over a separate login, a one-time code or a local approval (2026-12-11). **Cost later:** high if the login leaks; principals (Next #2) should replace it with the remote person's own signature.
