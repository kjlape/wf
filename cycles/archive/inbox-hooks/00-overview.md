# Cycle: inbox hooks

Status: done (13 slices, all done 2026-12-11; slice 13 passed on real GitHub and Fizzy, its run ids in its Status line; shipped in 0.7.0; archived). Written 2026-12-10. `pitches/inbox-hooks.md` (one medium cycle, decided by the owner). Built on branch `inbox-hooks`, one worktree per slice, test-first, a commit per step.

## Goal

An agent's open question goes out to the services the owner has configured as hooks (GitHub Issues and Fizzy first), and the owner's answer given there comes back as a signed owner answer, as if the owner had typed `wf reply`, saying which hook and which remote person it came through. The remote item closes however the question ends. A failing hook shows where the owner looks. wf's core speaks one written protocol to adapters, which are executables anyone can write.

What is already there:
- **The user config** is `Config` (`lib/wf/config.rb:15`): `$XDG_CONFIG_HOME/wf/config.toml` (`:40`), only strings and string lists, sections checked against `KEYS` (`:19`). A section header is one bare word (`SECTION`, `:22`), so `[hooks.github]` is refused today; an unknown section is an error naming the line (`:70`). Values in a section are validated per key (`section_value`, `:92`).
- **Open questions** come from `Views.asked_of_owner(store)` (`lib/wf/views/support.rb:46`): live runs with an open, unanswered, undelivered question, as `Views::Asked` (`:42`: `run, step, role, question, bound_key_id, asked_at, seq, options`). A question's id is its event id, `"#{run}:#{seq}"` (`lib/wf/store.rb:107`).
- **Every project on the machine** is `Stores.machine(env:, clock:)` (`lib/wf/stores.rb:33`), built from `Projects#all` (`lib/wf/projects.rb:30`); each root has a project `name` (from the origin URL, `lib/wf/project.rb:94`) and its own `Store`. `Stores#route` (`lib/wf/stores.rb:55`) turns `<run>@<project>` into a store and a run.
- **Recording an answer** is `Actions::Reply.call(store:, run:, text:, key:, pick:)` (`lib/wf/actions/reply.rb:30`), shared by `wf reply` (`lib/wf/reply.rb:55`), the TUI (`lib/wf/tui.rb:210`, `:220`) and the acceptance harness (`test/support/acceptance.rb:130`). It refuses a run that is not live (`actions/reply.rb:66`, `Store#not_live_reason`, `lib/wf/store.rb:86`) and an answered question (`:63`); it appends a signed `question.answered{question, text_ref[, pick]}` (`:69`–`:74`).
- **The fold** takes an owner-signed `question.answered` (`lib/wf/projection.rb:139`) in `answer!` (`:191`), checked by `answer_rejection` (`:199`); `close_question!` (`:214`) moves the question to `closed_question` on `step.entered` (`:259`) and `run.ended` (`:294`). Signatures cover the whole payload, so a new payload key is signed with no change to `Signatures`.
- **Showing an answer:** `Views.asked` (`lib/wf/views/support.rb`, the `asked:` line of `wf status` and `wf show`) and `Views::Run::Question` / `question` / `question_rows` / `question_text` (`lib/wf/views/run.rb:31`, `:89`, `:104`, `:114`), which the TUI's run view and pager reuse. `picked:` is `Views.picked` (`lib/wf/views/support.rb:92`).
- **The owner key** is `OwnerKey.load(OwnerKey.dir(env))` (`lib/wf/owner_key.rb:15`, `:32`), under `$XDG_STATE_HOME/wf/owner/`; the user state home is `Project.state_home(env)` (`lib/wf/project.rb:27`).
- **The daemon** boots `Recovery` in a thread from `Daemon#boot` (`lib/wf/daemon.rb:143`) and stops it in `hold`'s `ensure` (`:133`); `Recovery#start` / `#stop` (`lib/wf/daemon/recovery.rb:61`, `:68`) are the pattern for a second thread. The daemon's own lines go to `@out`, which `wf daemon start` points at `daemon.log` (`lib/wf/daemon/paths.rb:25`, `lib/wf/daemon/commands/start.rb:70`). `wf daemon status` prints in `Commands::Status#print` (`lib/wf/daemon/commands/status.rb:35`), `herdr` at `:41`.
- **The TUI's top line** is `Frame.header` (`lib/wf/tui/frame.rb:141`), whose notes come from `App::Machine` (`lib/wf/tui/app.rb:457`), built each poll by the CLI's `tui_machine` (`lib/wf/cli.rb:564`) and passed through `Tui.poll` (`lib/wf/tui.rb:230`) as `machine:`. The CLI hands the TUI its lambdas in `CLI#tui` (`lib/wf/cli.rb:646`).
- **CLI dispatch** is `CLI#call` (`lib/wf/cli.rb:65`); `wf daemon` is dispatched to its own command class (`:89`), the pattern `wf hooks` follows.
- **The gem** ships `lib/**/*.rb`, `exe/*` and `skill/**/*` only (`wf.gemspec:12`); nothing under `adapters/` would be installed today.
- **Precedent for stubbed executables and opt-in smoke tests:** fixtures in `test/fixtures/` (`stub-agent.sh`, `wf-daemon-child`) and `test/herdr_smoke_test.rb`, which skips without herdr and runs under `rake smoke` (`Rakefile:17`), excluded from `rake test` (`Rakefile:7`).
- **LEAKS** ends at §24 (the multiplexers cycle's); this cycle's event change is §25.

## Decided (owner, 2026-12-10)

The pitch's Solution, decisions 1 to 18, which include the owner's answers to this plan's open items (below). In short: one adapter process per call with verbs `forward`, `poll` (every open item of the hook in one call) and `close`, one JSON object in and one out; `[hooks.<name>]` tables in the user config, `adapter` looked up on PATH, then among wf's bundled `adapters/`, the table holding the `whitelist` and the adapter's own settings, no per-project or per-workflow hooks; keys `<run>:<seq>` plus project, a per-hook state file under `$XDG_STATE_HOME/wf/`, the key also embedded in the remote item; a daemon thread about every 30s with capped back-off, and `wf hooks poll` for one pass; one GitHub issue per question labelled `wf` and `wf:<project>`, the repository from a project-to-repository mapping with an optional `default_repo`; one comment per option; the 👍 is the send button (a whitelisted 👍 on an option comment picks it, with the same person's earlier comment as its note; a whitelisted 👍 on their own comment answers outside the options; on a question without options a bare whitelisted comment answers), the same on Fizzy; the first completed answer wins and later signals are ignored and noted; the remote item closed with a comment however the question ends, later replies ignored; an answer to a run that isn't live held as pending and recorded once the run is live again, or dropped and noted if the question ends first; Fizzy on one board, optionally one column, the card closed when the question ends; failures in `wf hooks`, `wf daemon status`, the daemon log and the TUI, with a TUI note for an ignored reply; `question.answered`'s optional `via` (hook, remote author, remote item URL), signed as usual, shown in the history and the TUI, with a LEAKS entry; adapters in this repository under `adapters/`.

## Decided in this plan (change before slice 01 starts if wrong)

These are smaller choices the plan needs to name interfaces between parallel slices. None is a UX choice the pitch left to the owner; those are under "Open items for the owner".

P1. **Trust and the answer rules are applied in the core, not in the adapters.** `poll` reports raw signals of two kinds: `{key, kind: "comment", id, author, text, at, url, option}` for every comment on the item (`option`: N for one of wf's own option comments, else null; wf's own other comments are not reported), and `{key, kind: "thumbs_up", comment_id, by, at}` for every 👍 on any of them. Every comment wf posts carries a marker (`wf:option N`, `wf:closed`), so adapters tell wf's comments from the owner's by marker, trusted only as the last line of something the adapter's own account posted (which may be the owner's own account). wf applies the whitelist and the 👍 rules (owner decisions 10, 11; slice 03) in one place, so every adapter gets them right by construction and a push relay can later hand wf the same `signals` shape. Authors are compared exactly, ignoring case.
P2. **The protocol spec** is `adapters/PROTOCOL.md` (slice 01), versioned with `"protocol": 1` in every request. Its request and result shapes:
   - `forward`: in `{protocol, verb, hook: {name, settings}, question: {key, project, run, seq, workflow, step, role, text, options: [{label, description}], asked_at}}`; out `{ref, url}` or `{error}`.
   - `poll`: in `{protocol, verb, hook, items: [{key, ref}]}`; out `{signals: [...]}` (P1), with `gone: [key, ...]` for items deleted on the service and `errors: {key => message}` for items it couldn't read, or `{error}`.
   - `close`: in `{protocol, verb, hook, item: {key, ref}, outcome: {kind, text}}`; out `{}`, `{gone: true}` or `{error}`.
   - An adapter exits 0 with one JSON object on stdout; anything else (a non-zero exit, no JSON, a timeout of 60s) is the hook failing, with stderr's last line as the error. `{error}` from `poll` or `close` is the hook failing too; `{error}` from `forward` is only that question not forwarded (owner decision, 02b): shown as `not forwarded: <reason>`, retried each pass, never the hook failing.
P3. **The key** as wf spells it to adapters and in state is `<run>:<seq>@<project>`, mirroring `Stores`' `<run>@<project>`; the state entry also keeps the project's state root, because names can repeat across checkouts.
P4. **The state file** is `$XDG_STATE_HOME/wf/hooks/<name>.json`, written atomically (tmp + rename) under an flock on `<name>.lock`, so the daemon thread and a manual `wf hooks poll` never interleave. Its fields: `items: {key => {root, ref, url, forwarded_at, closed_at?, gone_at?, pending?}}`, `last_poll`, `error`, `failing_since`, `not_forwarded: {key => reason}` (questions the adapter refused in the last forward phase; not the hook failing, 02b), `ignored: [{key, author, why, at}]` (the last 20). `pending` is a held answer, `{text, pick, via, at, since}` (owner decision O4). Slice 02 writes the first four item fields, the health fields and `not_forwarded`; 03 adds `pending` and `ignored`; 05 adds `closed_at`. Nothing is ever appended to a run's log for delivery bookkeeping (pitch, Rabbit Holes).
P5. **A pass** (`Hooks::Pass`) runs, per hook, forward then poll then close. `wf hooks poll` runs one pass for every hook and exits 0 when every hook succeeded, 1 when any failed (its error printed). The daemon runs the same pass per hook on its own timer.
P6. **Config nesting.** A hook's own settings may be strings, string lists, or one level of sub-table with quoted keys, so GitHub's mapping reads naturally:
   ```toml
   [hooks.github]
   adapter = "wf-hook-github"
   whitelist = ["octocat"]

   [hooks.github.repos]
   "acme/storefront" = "example/inbox"
   ```
   `adapter` and `whitelist` are wf's; every other key is passed to the adapter as `hook.settings`, untouched.
P7. **Bundled adapters are found after PATH.** `adapter` is looked up on PATH first (the owner's own wins); failing that, in wf's own `adapters/*/<adapter>` (shipped in the gem by 01). So `adapter = "wf-hook-github"` works with no link step (owner decision O3).
P8. **Back-off:** 30s between passes per hook; after a failure, 60s, 120s, 240s, capped at 300s; one success returns to 30s.
P9. **Adapters are Ruby scripts** using a small shared helper, `adapters/lib/wf_hook.rb` (read the request, dispatch the verb, write the result or `{error}`), so they need nothing wf's gem does not already need. They do not `require "wf"`.

## The owner's answers to the open items (2026-12-10)

The plan raised five items with proposed defaults; the owner answered them all. They are folded into the pitch (decisions 6, 9, 10, 11, 12, 13) and the slices.

| # | Item | Decided | Built by |
|---|---|---|---|
| O1 | GitHub: a project with no repository in the mapping | As proposed: an optional `default_repo` in the hook's settings. Without it, an unmapped project's question is not forwarded, and `wf hooks` says `not forwarded: no repo for acme/storefront`. | 06 (the adapter returns `{error: "no repo for <project>"}` for that question); 02b keeps it in the state's `not_forwarded`, not as the hook failing; 11 shows it |
| O2 | How a pick, a note and an answer in the owner's words are sent | **Changed from the proposal.** The 👍 is the send button: nothing is answered until a whitelisted user puts a 👍 on a comment. A 👍 on one of wf's option comments picks it; the same person's own comments posted **before** the 👍 become its note, and comments after it are not part of the answer. A 👍 on their **own** comment is an answer outside the options, that comment's text and no pick: `Actions::Reply` with `pick: nil` (`lib/wf/actions/reply.rb:59`, `:69`), which since 0.5.0 is delivered to the agent as none of its options, with the instruction to reconsider. On a question **without** options, a bare whitelisted comment answers by itself (and a 👍 on one's own comment works too); on a question with options, a bare comment answers nothing. The first completed answer wins; later signals are ignored and noted. No time window is needed: the order comes from the service's own timestamps, not from poll passes. | 03 (rules); 06–09 (adapters report every comment and every 👍 with its time) |
| O3 | Where bundled adapters are found | As proposed: PATH first, then wf's own `adapters/` (P7). | 01 |
| O4 | A question whose run is stale or paused | **Changed from the proposal.** The remote item stays open. A completed answer that arrives while the run isn't live is neither refused nor closed: it is held as `pending` in the hook's state and recorded once the run is live again, if the question is still open. Until it is recorded it follows its author's latest choice, which a newer 👍 of theirs changes and a removed one withdraws; nobody else's replaces it. If the question ends first, the item is closed with its outcome as usual, and the held answer is dropped and noted in `ignored`. | 03 (hold, then record); 05 (drop and note on close) |
| O5 | What the remote item says when closed | The slice 05 builder drafts the strings; **the owner reviews the exact strings before 05 merges.** | 05 |

## How the cycle runs

- One builder agent per slice, each in its own worktree branched from `inbox-hooks` after its dependencies merged, test-first (red, green, refactor), a commit per step; merge back into `inbox-hooks` when `rake test` passes. Set the slice's `Status:` line when it is done.
- **The AT rule:** AT-1 to AT-12 pass unchanged. An answer recorded without `via` writes exactly today's payload, so old logs replay and display as before.
- **No network in tests.** Adapter tests put a stub `gh` or `fizzy` first on PATH (a fixture script that records its arguments and replies from a canned JSON file); no test reaches GitHub or Fizzy. Core tests use the fake adapter, `test/fixtures/wf-hook-fake` (slice 01), which answers from a script file the test writes. Real services are only touched by the opt-in smoke tests (`rake smoke:hooks`, skipped without credentials) and by the owner in slice 13.
- The projection stays a pure fold and the views stay pure.
- Small choices go in the slice's own "Decisions (made while building)" section, not DECISIONS.md, so parallel branches don't collide there; the cycle's close-out copies them over.
- **Spec changes:** `adapters/PROTOCOL.md` is written by 01. A later slice that needs to change the protocol changes the spec in its own commit, says so in its Decisions, and the lanes it affects (C, D) rebase on it.
- README gets a `## Inbox hooks` section in 01, with one subsection per later slice that adds something; each slice edits only its own subsection.

```sh
bin/cycle use inbox-hooks
bin/cycle            # the slices and their Status: lines
```

## Slices

| # | Slice | Delivers | Depends on | Size |
|---|---|---|---|---|
| 01 | [wf hooks lists the configured hooks](01-wf-hooks-lists-the-configured-hooks.md) | `[hooks.<name>]` in config, `wf hooks` listing each hook and its resolved adapter, `adapters/PROTOCOL.md`, the adapter helper, the fake adapter, adapters in the gem | none | M ~170 |
| 02 | [a question reaches the adapter](02-a-question-reaches-the-adapter.md) | `wf hooks poll` forwards every open question once per hook, the state file, a failing adapter recorded | 01 | M ~195 |
| 03 | [a remote answer reaches the agent](03-a-remote-answer-reaches-the-agent.md) | `poll`, the whitelist, the 👍 rules (pick with an earlier note, own comment as other, bare comment without options), first completed answer wins, recorded through `Actions::Reply` with `via`; an answer to a run that isn't live held as pending; ignored signals noted | 02, 04 | M ~195 |
| 04 | [the answer says where it came from](04-the-answer-says-where-it-came-from.md) | `Actions::Reply`'s `via:`, `question.answered`'s `via`, `via github (octocat)` in `wf show`, `wf status`, the TUI run view and pager; LEAKS §25 | none | S ~60 |
| 05 | [the remote item closes when the question ends](05-the-remote-item-closes-when-the-question-ends.md) | `close` with the outcome on every way a question ends, a held answer dropped and noted when its question ends; closed items no longer polled; the closing strings reviewed by the owner before merge | 02 (merges after 03) | S ~105 |
| 06 | [a question opens a GitHub issue](06-a-question-opens-a-github-issue.md) | `adapters/github-issues/wf-hook-github`: `forward` (issue, labels, key marker, option comments, repo mapping) and `close` | 01 | S ~115 |
| 07 | [a GitHub reply comes back](07-a-github-reply-comes-back.md) | the GitHub adapter's `poll`: every comment and every 👍 on any comment, with times, as signals | 06 | S ~105 |
| 08 | [a question opens a Fizzy card](08-a-question-opens-a-fizzy-card.md) | `adapters/fizzy/wf-hook-fizzy`: `forward` (card on the board and column, key marker, option comments) and `close` | 01 | S ~100 |
| 09 | [a Fizzy reply comes back](09-a-fizzy-reply-comes-back.md) | the Fizzy adapter's `poll` | 08 | S ~100 |
| 10 | [the daemon polls the hooks](10-the-daemon-polls-the-hooks.md) | a daemon thread running a pass per hook every 30s, back-off to 300s, lines in the daemon log | 02 | S ~90 |
| 11 | [a failing hook shows in wf hooks and daemon status](11-a-failing-hook-shows-in-wf-hooks-and-daemon-status.md) | health, open count, last poll and ignored replies in `wf hooks`; a `hooks` line per hook in `wf daemon status` | 02 | S ~75 |
| 12 | [the TUI shows a failing hook and an ignored reply](12-the-tui-shows-a-failing-hook-and-an-ignored-reply.md) | a header note while a hook fails; a notice for each newly ignored reply | 02 (merges after 03) | S ~75 |
| 13 | [a real question through GitHub and Fizzy](13-a-real-question-through-github-and-fizzy.md) | the owner's real run: a real agent's question answered from a phone on each service | all | owner |

Sizes are non-test LOC, bottom-up × 1.5 (see Calibration). Total ≈ 1,385.

## Parallel lanes

```
lane A (core loop)   01 ──> 02 ──┬──> 03 ──┐
lane B (event)       04 ─────────┘         │
                                 ├──> 05 ──┤ (05 merges after 03)
lane C (GitHub)      01 ──> 06 ──> 07 ─────┤
lane D (Fizzy)       01 ──> 08 ──> 09 ─────┤
lane E (daemon)            02 ──> 10 ──────┤
lane F (surfacing)         02 ──> 11 ──────┤
                           02 ──> 12 ──────┴──> 13 (owner)
                                 (12 merges after 03)
```

| Wave | Slices in parallel | Starts when |
|---|---|---|
| 0 | 01, 04 | now (04 shares no file with 01) |
| 1 | 02, 06, 08 (and 04 if still running) | 01 merged |
| 2 | 03, 05, 07, 09, 10, 11, 12 | 02 merged (03 also needs 04; 07 needs 06; 09 needs 08) |
| 3 | 13 | everything merged |

Up to seven builders at once in wave 2. Without parallel worktrees the order is 01, 04, 02, 03, 05, 06, 07, 08, 09, 10, 11, 12, 13.

### Files each slice touches

| Slice | Lane | Files (new files in italics) |
|---|---|---|
| 01 | A | `lib/wf/config.rb`, *`lib/wf/hooks.rb`*, *`lib/wf/hooks/command.rb`*, `lib/wf/cli.rb` (dispatch, USAGE), `wf.gemspec`, *`adapters/PROTOCOL.md`*, *`adapters/lib/wf_hook.rb`*, *`test/fixtures/wf-hook-fake`*, README (`## Inbox hooks`), `test/config_test.rb`, *`test/hooks_command_test.rb`*, *`test/wf_hook_helper_test.rb`* |
| 02 | A | *`lib/wf/hooks/call.rb`*, *`lib/wf/hooks/state.rb`*, *`lib/wf/hooks/pass.rb`*, `lib/wf/hooks/command.rb` (`poll`), `lib/wf/hooks.rb`, README (its subsection), *`test/hooks_forward_test.rb`*, *`test/hooks_state_test.rb`* |
| 03 | A | *`lib/wf/hooks/answers.rb`*, `lib/wf/hooks/pass.rb` (poll phase), `lib/wf/hooks/state.rb` (`ignored`, `pending`), `adapters/PROTOCOL.md` (only if a signal field changes), README, *`test/hooks_answers_test.rb`*, *`test/hooks_poll_test.rb`* |
| 04 | B | `lib/wf/actions/reply.rb`, `lib/wf/projection.rb` (`answer!`, `answer_rejection`), `lib/wf/views/support.rb`, `lib/wf/views/run.rb`, `LEAKS.md` (§25), `test/reply_test.rb` or *`test/reply_via_test.rb`*, `test/question_projection_test.rb`, `test/question_show_test.rb` |
| 05 | A | *`lib/wf/hooks/outcome.rb`*, `lib/wf/hooks/pass.rb` (close phase), `lib/wf/hooks/state.rb` (`closed_at`), README, *`test/hooks_close_test.rb`* |
| 06 | C | *`adapters/github-issues/wf-hook-github`*, *`test/fixtures/gh-stub`*, *`test/adapter_github_test.rb`*, *`test/adapter_github_smoke_test.rb`*, `Rakefile` (`smoke:hooks`), README (its subsection) |
| 07 | C | `adapters/github-issues/wf-hook-github` (`poll`), `test/fixtures/gh-stub` (if it needs another canned route), `test/adapter_github_test.rb`, `test/adapter_github_smoke_test.rb` |
| 08 | D | *`adapters/fizzy/wf-hook-fizzy`*, *`test/fixtures/fizzy-stub`*, *`test/adapter_fizzy_test.rb`*, *`test/adapter_fizzy_smoke_test.rb`*, `Rakefile` (`smoke:hooks` file list), README (its subsection) |
| 09 | D | `adapters/fizzy/wf-hook-fizzy` (`poll`), `test/fixtures/fizzy-stub`, `test/adapter_fizzy_test.rb`, `test/adapter_fizzy_smoke_test.rb` |
| 10 | E | `lib/wf/daemon.rb` (`boot`, `hold`'s `ensure`), *`lib/wf/daemon/hooks_loop.rb`*, README, *`test/daemon_hooks_test.rb`* |
| 11 | F | `lib/wf/hooks/command.rb` (listing), `lib/wf/daemon/commands/status.rb`, README, `test/hooks_command_test.rb`, `test/daemon_cli_test.rb` |
| 12 | F | `lib/wf/tui/app.rb` (`App::Machine`), `lib/wf/tui/frame.rb` (`header`, notice), `lib/wf/cli.rb` (`tui_machine`), README (TUI paragraph), `test/tui_*_test.rb` |
| 13 | owner | this slice's file only |

### Where lanes collide

| Hot file | Slices | How it stays cheap |
|---|---|---|
| `lib/wf/config.rb` | 01 only | every later slice reads `Config#hooks`; none edits the parser. A slice that needs a new config shape stops and asks |
| `lib/wf/daemon.rb` | 10 only | two lines (`boot`, `ensure`); the loop lives in `daemon/hooks_loop.rb` |
| `lib/wf/tui.rb`, `lib/wf/tui/app.rb`, `lib/wf/tui/frame.rb` | 12 only | 04's `via` reaches the TUI's run view through `lib/wf/views/run.rb`, which `frame.rb` already calls; 04 does not touch the TUI files |
| `lib/wf/cli.rb` | 01 (dispatch), 12 (`tui_machine`) | different methods; 02 and 11 work in `hooks/command.rb` instead |
| `LEAKS.md` | 04 only | §25 |
| `lib/wf/hooks/pass.rb` | 02 (creates), 03 (poll phase), 05 (close phase) | **03 and 05 collide here.** Each phase is its own file (`answers.rb`, `outcome.rb`); `pass.rb` gains one call per phase. 05 merges after 03 and rebases one line |
| `lib/wf/hooks/state.rb` | 02 (creates), 03, 05 | **03 and 05 collide here.** P4 names every field up front; each adds its own accessors in a separate block |
| `lib/wf/hooks/command.rb` | 01 (creates), 02 (`poll`), 11 (listing) | 02 adds a subcommand, 11 changes the listing; 11 starts after 02 merged |
| `adapters/PROTOCOL.md` | 01 (writes); 03, 06–09 read | a change is its own commit, announced in the slice's Decisions; lanes C and D rebase on it |
| `adapters/lib/wf_hook.rb` | 01 only | lanes C and D use it; a needed change goes back to lane A as a small commit, not into an adapter slice |
| `Rakefile` | 06, 08 | both add a file to the `smoke:hooks` list; 06 creates the task, 08 rebases one line |
| `wf.gemspec` | 01 only | `adapters/**/*` is added once |
| `README.md` | 01, 02, 03, 05, 06, 08, 10, 11, 12 | one subsection each under `## Inbox hooks` (12 edits the TUI paragraph); trivial rebases |
| `test/hooks_command_test.rb` | 01, 11 | 11 starts after 02 merged; 01 is long merged |

Lanes B, C, D and E share no product file with each other. Lane A's 03 and 05 are the only two wave-2 slices that touch the same product files.

## Done check (pitch) → slices

| # | Check | Delivered by | Proven where |
|---|---|---|---|
| 1 | a `[hooks.<name>]` table is read; a malformed one is refused naming its line; `wf hooks` lists hooks and whether each adapter is found | 01 | `test/config_test.rb`, `test/hooks_command_test.rb` |
| 2 | the protocol is written down, and a fake adapter speaks it | 01 | `adapters/PROTOCOL.md`; `test/wf_hook_helper_test.rb` |
| 3 | an open question is forwarded once per hook, with its key; a second pass forwards nothing; a lost state entry is rebuilt from the adapter, not duplicated | 02 (core), 06, 08 (embedded key) | `test/hooks_forward_test.rb`, adapter tests |
| 4 | a whitelisted 👍 on an option picks it, with the same person's earlier comment as its note; a 👍 on one's own comment answers outside the options; a bare comment answers only a question without options; the first completed answer wins; anyone else is ignored and noted; an answer to a run that isn't live is held and recorded when it is live again | 03 | `test/hooks_answers_test.rb`, `test/hooks_poll_test.rb` |
| 5 | the answer is a signed owner answer with `via`, delivered to the agent like a `wf reply` | 03, 04 | `test/hooks_poll_test.rb` (a fake-agent run), `test/reply_via_test.rb` |
| 6 | `wf show` and the TUI's run view show `via github (octocat)` | 04 | `test/question_show_test.rb`, `test/tui_run_view_test.rb` |
| 7 | the remote item closes with a comment when the question is answered remotely, answered locally, or its step or run ends; a held answer is dropped and noted; later replies are ignored; the owner has reviewed the strings | 05 | `test/hooks_close_test.rb` |
| 8 | GitHub: one issue per question, labels `wf` and `wf:<project>`, repo from the mapping, a comment per option, poll and close | 06, 07 | `test/adapter_github_test.rb` (stub `gh`); `rake smoke:hooks` |
| 9 | Fizzy: one card on the board (and column), a comment per option, poll and close | 08, 09 | `test/adapter_fizzy_test.rb` (stub `fizzy`); `rake smoke:hooks` |
| 10 | the daemon polls every ~30s with capped back-off, logging failures | 10 | `test/daemon_hooks_test.rb` |
| 11 | a failing hook shows in `wf hooks` and `wf daemon status` | 11 | `test/hooks_command_test.rb`, `test/daemon_cli_test.rb` |
| 12 | the TUI shows a failing hook and an ignored reply | 12 | `test/tui_*` |
| 13 | a real question answered from a phone through each service | 13 | the owner |

## Prerequisites

| Prerequisite | Needed by | Delivered by | Status |
|---|---|---|---|
| `gh` CLI, authenticated, with `gh issue create/close/comment` and `gh api` | 06, 07 (real use, smoke) | none | present on the owner's machine: `gh version 2.106.1`; tests stub it |
| GitHub reactions on issue comments readable through `gh api repos/<o>/<r>/issues/comments/<id>/reactions` with `content: "+1"`, the reacting `user.login` and `created_at` | 07 | none | assumption from GitHub's REST API; settled by `rake smoke:hooks` in 07. The 👍 rules (O2) need the reaction's time to compare with comments' |
| `fizzy` CLI with `card create/close/column`, `comment create/list`, `reaction list` | 08, 09 | none | present: `fizzy version 4.0.1`; `fizzy commands` lists `card close`, `card column`, `comment create`, `comment list`, `reaction list` ("reactions on cards and comments") |
| A Fizzy reaction's content can be 👍 and is readable with its author and time | 09 | none | assumption: `fizzy reaction --help` says reactions exist on comments, not their shape; settled by `rake smoke:hooks` in 09. Without a reaction time, the adapter reports the time it first saw the 👍 (kept in no state: the first poll that sees it); 09 records which it got |
| The daemon can read the owner key | 03 (via 10) | none | the key is in `$XDG_STATE_HOME/wf/owner/` and the daemon runs as the same user with the same `XDG_STATE_HOME` (it already reads the same state home for `Projects`); a daemon installed as a user service with a different environment would not find it: 10 checks and logs `hooks: no owner key` instead of failing silently |
| New config keys: `[hooks.<name>]` `adapter`, `whitelist`, adapter settings | 01 | 01 | new |
| Gem files: `adapters/**/*` | 01 | 01 | new |

No new gems.

## Calibration

Departure from `draft-slices`, as in the daemon and structured-questions cycles: there are no PRs to calibrate against (no GitHub remote for work; it lands by merging a cycle branch). `team norm: not established`; sizes are bottom-up × 1.5, S ≤ ~120, M ≤ 200. The last cycle, structured-questions, estimated 430 non-test `lib/` LOC for slices 01–04 and shipped 358 (`git diff --shortstat 7e0aede 0ff74ab -- lib exe`: 289 insertions, 69 deletions), a ratio of 0.83, so × 1.5 has been generous. Recompute after 01, 02 and 04 land and re-estimate 03 and 05 if they ran over. 02 sits at the breakpoint (~195): if its bottom-up passes 140 once written, split the state file and failure recording (02b) from forwarding.

## Risks

| Risk | Affects | Mitigation |
|---|---|---|
| The daemon thread and a manual `wf hooks poll` run a pass on the same hook at once and forward twice | 02, 10 | P4's flock on the hook's lock file around each pass; the key embedded in the remote item (06, 08) means even a lost state file finds the existing item |
| A remote answer is recorded twice (two passes see the same 👍), or a held answer is recorded twice | 03 | `Actions::Reply` refuses an answered question (`actions/reply.rb:63`); 03 treats that refusal as "already answered", not as a failure |
| A service gives no reaction time, so "a comment before the 👍" can't be ordered | 03, 09 | P1's `at` on a 👍 is required by the spec; an adapter that can't get one reports when it first saw it (see Prerequisites), which errs toward taking an earlier comment as the note |
| The whitelist is the whole trust model; a misconfigured whitelist (empty) would accept nothing, or a typo accept the wrong person | 01, 03 | 01 refuses a hook without `whitelist` or with an empty one; 03 compares exactly (ignoring case); every accepted answer records `via.author` |
| GitHub's or Fizzy's real JSON differs from the stubs | 07, 09 | the stubs are recorded from real `--json` output where possible; `rake smoke:hooks` and slice 13 against the real services |
| Polling every open item every 30s hits API rate limits with many questions | 07, 09 | one `poll` call per hook per pass (decision 5); the adapter batches; questions are few. Revisit with real use |
| A slow adapter blocks the daemon's pass for other hooks | 10 | one thread per hook in the loop, or a 60s call timeout (P2); 10 picks |
| `via` on `question.answered` changes a signed core event | 04 | optional key: a plain answer writes exactly today's payload (AT rule); LEAKS §25 |

## Release

- **Version:** a minor bump, **0.7.0**: a new command (`wf hooks`), new config, new daemon behavior and an additive event field. Nothing existing changes meaning.
- **`skill/wf-migrate/0.7.0.md`: not needed.** Workflows say and do nothing new: hooks are user config, outside any `workflow.rb`, and `wf ask` / `wf reply` are unchanged. If a slice ends up changing what an agent is told (it should not: a No Go), add one then.
- Offer the owner the release once 01–12 are merged and `rake test` passes; 13 can follow it, as structured-questions' real run was skipped before 0.5.0.

## Slice audit

- **Minimal:** every slice traces to a pitch decision and a done check. Left out as not asked: webhooks or any listener, other adapters, per-project hooks, intake, remote dismiss/resume, notifications on failure (pitch No Gos and Rabbit Holes).
- **Sufficient:** call sites. `Actions::Reply.call` gains an optional `via:`; its callers `lib/wf/reply.rb:55`, `lib/wf/tui.rb:220` and `test/support/acceptance.rb:130` pass nothing and are unchanged (04); the new caller is `Hooks::Answers` (03). `Config.new` is built only by `Config.load` (`lib/wf/config.rb:57`); `Config#hooks` is new (01). `Daemon#boot` gains one line (10). `App::Machine` is built only in `tui_machine` (`lib/wf/cli.rb:567`) and tests (12).
- **No duplication:** trust and the answer rules live once, in the core (P1), not per adapter; recording goes through `Actions::Reply` only; outcome text is made once (05) and handed to `close`.
- **Right-sized:** every code slice ≤ 200 by estimate; 02 is at the edge and has a named split.
- **Floor:** 04 (~60) is kept apart from 03: it is a different job (the history says who answered), it is a core event change with its own LEAKS entry, it can ship and be tested with no hook at all, and separating it lets it run in wave 0. 06/07 and 08/09 are split along the operation axis (forward and close vs poll), each observable through the stubbed CLI.
- **Ships progress:** each slice's Job names an actor and a command, test or log line.

## Departures from the draft-slices procedure

- **Layout:** `cycles/inbox-hooks/` (now `cycles/archive/inbox-hooks/`), not `slices/inbox-hooks/`: this repository's cycles live under `cycles/` and `bin/cycle` reads that layout. Slice files follow the repository's format (Status line, Goal, Behavior, Tests, Done when) with the skill's Job, size, axis, dependencies and Deployment added.
- **Parallel lanes over strict sequence:** the developer asked for the widest honest `Depends` graph; the skill orders strictly by default. Lanes are disjoint by product file except where "Where lanes collide" says.
- **Slice 01 is a walking skeleton of the CLI surface** (`wf hooks` lists hooks and resolves adapters) plus the protocol spec, rather than an end-to-end forward: the spec has to exist before lanes C and D start, and a forward in 01 would push it past 200 LOC.
- **No product review:** there is no `pitches/.reviews/inbox-hooks.md`. The owner shaped the pitch and decided its eleven open questions on 2026-12-10 when asking for this plan. Recorded as an exception, not as a passing review or an approved bet.
- **Open items** were raised with proposed defaults (O1–O5) rather than decided, as the developer asked; the owner has since answered them, changing O2 and O4.
- **Owner slice:** 13 is a real-use check, like structured-questions 05; the skill would call it a ship checkpoint. It is a slice here because `bin/cycle pick` stops at a `Status:` that mentions the owner.
- **Calibration:** no PRs (above).

## Ship checkpoints

- After 02: `wf hooks poll` with the fake adapter forwards a real open question from a live run on this machine.
- After 06 and 08: `rake smoke:hooks` against a throwaway repository and board (manual, opt-in).
- After 12: the release offer (0.7.0).
- 13: the owner's real run.
