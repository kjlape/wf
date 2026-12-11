# Cycle: trust and step hooks

Status: done (19 slices, all done 2026-12-11: 16 built, the security review, and the owner's two tries, 07 and 19, both passed on real GitHub and Fizzy, their run ids in their Status lines; shipped: approval steps in 0.9.0, trust requests in 0.10.0; archived). Written 2026-12-11. Pitch: `pitches/trust-and-step-hooks.md`, approved by the owner 2026-12-11 (one large cycle, steps first). Drafted with the `draft-slices` skill; see "Departures" at the end.

## Goal

The two things that still bring the owner to the machine go where their questions already go. An owner step reaches GitHub or Fizzy and is answered there (01 to 07, **released by itself**). A run refused because its workflow isn't trusted asks there too; one 👍 trusts the code shown and starts it (08 to 19).

## What's there already (checked at 0.8.0 plus the faster tests, `bbc94bd`)

- **A pass** (`lib/wf/hooks/pass.rb`) forwards, polls and closes one hook under its state lock. It knows only questions: candidates `pass.rb:142`, keys split at `:86` and `:132`, recording `poll.rb:166` and `:196`, endings `close.rb:49` and `outcome.rb`. The 👍 rules (`answers.rb`) are pure and general. `Call` sends `protocol: 1` always (`call.rb:27`).
- **Config:** `adapter` and `whitelist` are wf's and required (`config.rb:34`, `:165`); every other key goes to the adapter. Values are strings and lists of strings only, hence `public_trust = "yes"`.
- **An owner step:** `Views.waiting_on_owner` (`views/support.rb:38`) finds it by the last runner `turn.started`, which a resume or a detach doesn't repeat (`executors/human.rb`). So that event's id is the visit's. `Actions::Answer` (`actions/answer.rb:23`) appends without checking the log hasn't grown; `Reply` does (`after:`, `store.rb:100`).
- **Trust:** one file per digest (`trust.rb`); the refusal is `Loader.load_bundle` (`trust.rb:59`), rescued in `CLI#run` with everything else (`cli.rb:221`, `:254`). Nothing about the run is kept. The project isn't noted until after that check, so one never run isn't in `Stores.machine`.
- **Starting a run in the background:** `CLI#run_in_daemon` (`cli.rb:318`) and the `start` op. The op waits for the run's own `run.started`, by pid since detach (`daemon/children.rb`). Each connection has its own thread (`daemon/server.rb:39`), so the daemon's own threads can ask too. Stopping refuses it.
- **The code a run used** is a blob in its project's store, named by `workflow.bound`'s digest (`runner.rb`, `start`). That's what a request is compared with, so nothing new has to be kept.
- **What detach changed here:** `CLI#run` gained an `ensure` and a terminal check; `Daemon.child?(env)` says a process is the daemon's child, which 10 needs; inbox entries gained `terminal`. None of it moves a seam this cycle uses.
- **Tests** run a process per file, side by side (`rake test`; `TEST=<file>` for one). Each forks from a process that has loaded `wf`, so **a new file under `lib/` must be required from `lib/wf.rb` or what it requires**. The stub CLIs run `ruby --disable-gems`: the adapters and their helper use the standard library only.
- **LEAKS** ends at §25. 03 takes §26, 14 takes §27.

## Decided

The owner's decisions are 1 to 19 in the pitch. The plan's own:

P1. **Kinds.** A thing hooks send is a kind: one file in `lib/wf/hooks/kinds/` with the interface in slice 01. `pass.rb`, `poll.rb` and `close.rb` are edited by 01 alone.
P2. **Protocol 2** is for steps and trust, questions stay at 1; its whole text is in slice 02, which writes it into PROTOCOL.md, trust's parts included, so the adapter lanes need nothing from the core lanes. wf writes every word that's posted; adapters render `text` and `literal` blocks and split them.
P3. **Waiting runs** live in `$XDG_STATE_HOME/wf/waiting/`, one request per project and code (slice 08). Only `Wf::Waiting` writes there.
P4. **At most once.** A run is claimed under the waiting store's lock before it's started, and never started again if that went wrong.
P5. **Lock order:** a hook's state lock, then the waiting store's. Nobody holds the waiting store's lock while starting a run or calling an adapter.
P6. **Two branches.** Steps merge into `remote-owner`. Trust (08 on) merges into `remote-owner-trust`, kept rebased on `remote-owner`, until 07 has passed and steps are released. The security review (18) gates its merge.

## How the cycle runs

- One builder per slice, each in its own worktree, branched from the slice's branch (P6) after its dependencies merged; test-first; a commit per step; merged back when `rake test` passes, with the slice's `Status:` set.
- **Names of tests** in the slices are the ones to write first. More are welcome.
- **The AT rule:** the acceptance tests pass unchanged. So do existing hook tests, except where a slice says.
- **No service in tests.** The fake adapter for the core; the stub `gh` and `fizzy` for adapters; `rake smoke:hooks` by hand.
- **Approved words** are quoted in the slices and must be used as they are. Four small strings are new; each slice that has one says to show it to the owner before it merges (04, 13, 14; `sends` in 02 follows the config's other errors).
- A change to PROTOCOL.md after 02 is its own commit, and both adapter lanes are told.
- Choices made while building go in the slice's own section, not DECISIONS.md.
- **This repository is public:** placeholders only, in tests and examples too.

```sh
bin/cycle use trust-and-step-hooks
bin/cycle            # the slices and their Status: lines
```

## Slices

| # | Slice | Delivers | Depends on | Lane | Size |
|---|---|---|---|---|---|
| 01 | [a question is one kind of item](01-a-question-is-one-kind-of-item.md) | the kind interface; questions behind it, nothing else changed | none | A | M ~130 |
| 02 | [a hook says what it sends](02-a-hook-says-what-it-sends.md) | `sends`; protocol 2 in PROTOCOL.md, the helper and the fake | none | B | M ~140 |
| 03 | [a step's answer says where it came from](03-a-steps-answer-says-where-it-came-from.md) | signed `via` on a step's answer; an answer tied to its visit; LEAKS §26 | none | C | S ~80 |
| 04 | [a step goes out and its answer comes back](04-a-step-goes-out-and-its-answer-comes-back.md) | the step kind, end to end on the fake | 01, 02, 03 | A | M ~150 |
| 05 | [a step opens a GitHub issue](05-a-step-opens-a-github-issue.md) | the GitHub adapter at protocol 2: steps, follow-up comments, code as code | 02 | D | S ~110 |
| 06 | [a step opens a Fizzy card](06-a-step-opens-a-fizzy-card.md) | the same on Fizzy | 02 | E | S ~110 |
| **07** | [real steps answered from a phone](07-real-steps-answered-from-a-phone.md) | **the owner's try; release 0.9.0, steps** | 01–06 | owner | owner |
| 08 | [a refused run waits](08-a-refused-run-waits.md) | the waiting store; `wf run`'s new lines | 02 | F | M ~180 |
| 09 | [trusting the workflow starts the waiting runs](09-trusting-the-workflow-starts-the-waiting-runs.md) | `wf trust` and the daemon start them, once | 08 | F | M ~180 |
| 10 | [a repeated run is turned away once](10-a-repeated-run-is-turned-away-once.md) | the warning | 09 | F | S ~50 |
| 11 | [the TUI says what trusting starts](11-the-tui-says-what-trusting-starts.md) | the review screen and the notices | 09 | H | S ~65 |
| 12 | [a trust request shows what will run](12-a-trust-request-shows-what-will-run.md) | the page: runs, code or what changed, nothing hidden | 08 | G | M ~165 |
| 13 | [a trust request goes out](13-a-trust-request-goes-out.md) | the trust kind: sent, added to, closed when trusted in wf or expired | 01, 02, 08, 09, 12 | G | M ~170 |
| 14 | [a 👍 trusts and starts](14-a-thumbs-up-trusts-and-starts.md) | approval, the post check; LEAKS §27 | 09, 13 | G | M ~150 |
| 15 | [a 👎 declines, and what changed is asked again](15-a-thumbs-down-declines-and-changed-code-is-asked-again.md) | declining, out of date, edited | 14 | G | M ~135 |
| 16 | [a trust request on GitHub](16-a-trust-request-on-github.md) | the react comment, added runs, 👎s, the post check, `public_trust` | 05 | D | M ~170 |
| 17 | [a trust request on Fizzy](17-a-trust-request-on-fizzy.md) | the same on Fizzy. **Cut first** | 06 | E | M ~150 |
| **18** | [the security review](18-the-security-review.md) | **gates trust's merge** | 08–16 (17) | review | review |
| **19** | [a real trust request](19-a-real-trust-request.md) | **the owner's try; the trust release** | 18 | owner | owner |

Sizes are non-test LOC, bottom-up × 1.5. Steps ≈ 720, trust ≈ 1,415 (1,265 without 17); 2,135 in all. Inbox hooks estimated 1,385 and its hook code and adapters are 1,835 lines today, comments included. So this is the larger cycle of the two, as the pitch said.

## Lanes and waves

```
A core      01 ──┬─> 04 ──┐
B protocol  02 ──┤        │
C event     03 ──┘        ├─> 07 owner: release steps
D GitHub    02 ─> 05 ─────┤          │
E Fizzy     02 ─> 06 ─────┘          │ (then remote-owner-trust may merge)
                                     │
F waiting   02 ─> 08 ─> 09 ─> 10     │
H TUI                   09 ─> 11     │
G request         08 ─> 12 ─> 13 ─> 14 ─> 15 ──┐
D GitHub    05 ─> 16 ──────────────────────────┼─> 18 review ─> 19 owner: release trust
E Fizzy     06 ─> 17 (cut first) ──────────────┘
```

| Wave | In parallel | Starts when |
|---|---|---|
| 0 | **01, 02, 03** | now: no file in common but `lib/wf/hooks.rb` (one line each) |
| 1 | 04, 05, 06, 08 | 04: all of wave 0. 05, 06, 08: 02 alone |
| 2 | **07 (owner)**; 09, 12 | 07: 04 to 06. 09, 12: 08 |
| 3 | 10, 11, 13; 16 | 10, 11: 09. 13: 09 and 12. 16: 05 |
| 4 | 14; 17 | 14: 13. 17: 06, after 16 if hands are short |
| 5 | 15 | 14 |
| 6 | 18, then 19 | all of trust, and 07 |

Trust's lanes don't wait for the owner's try of steps; only their merge into `remote-owner` does (P6). One at a time, the order is the numbers'. The longest chain is 02, 08, 09, 13, 14, 15, 18.

### Who owns which file

| File | Slices | Why it stays cheap |
|---|---|---|
| `lib/wf/hooks/{pass,poll,close,state}.rb` | 01 | the point of 01. 04 and 14 may each need one small fix there if 01 missed something; that's a commit of its own, named in the slice |
| `lib/wf/hooks/kinds.rb` | 01; a line each in 04, 13 | |
| `lib/wf/hooks/kinds/step.rb` | 04 | |
| `lib/wf/hooks/kinds/trust.rb` | 13, 14, 15 | one lane, in order |
| `lib/wf/hooks.rb` | 01 (requires), 02 (`Hook#sends`) | different lines |
| `lib/wf/hooks/call.rb` | 02 | 01 passes `protocol:` only when it isn't 1, so neither waits |
| `lib/wf/config.rb` | 02; one word in 08 | 08 follows 02 |
| `adapters/PROTOCOL.md`, `adapters/lib/wf_hook.rb`, `test/fixtures/wf-hook-fake` | 02 | all of version 2 at once |
| `adapters/github-issues/*`, its stub and tests | 05, 16 | one lane |
| `adapters/fizzy/*`, its stub and tests | 06, 17 | one lane |
| `lib/wf/actions/answer.rb`, `projection.rb`, `views/run.rb` | 03 | |
| `lib/wf/views/support.rb` | 04 | 03 needs nothing there |
| `lib/wf/waiting.rb` | 08, 09, 10; a method each in 13, 15 | lane F is past 09 before lane G reaches 13; 10 and 13 touch different methods |
| `lib/wf/cli.rb` | 08 (`run`'s rescue), 09 (`trust`), 10 (`run`), 11 (`tui`) | 08 to 10 are one lane; 11 is another method |
| `lib/wf/daemon.rb`, `daemon/ops/start.rb` | 09 | |
| `lib/wf/tui*.rb` | 11 | |
| `LEAKS.md` | 03 (§26), 14 (§27) | |
| `README.md` | most | a subsection each under `## Inbox hooks` |

## Done check (pitch) → slices

| Pitch decision | Slices | Proven in |
|---|---|---|
| 1, 8, 14 owner steps go out, every exit, with the request and the latest report | 04, 05, 06 | `hooks_step_test`, adapter tests, 07 |
| 2 the whitelist alone; the risk in LEAKS | 04, 14 | `hooks_step_test`, `hooks_reactions_test`, 18 |
| 3 a refused `wf run` asks; an edit doesn't | 08, 13, 15 | `waiting_cli_test`, `hooks_trust_decline_test` |
| 4, 12 one 👍 trusts and starts every waiting run | 14 | `hooks_trust_approve_test` |
| 5 `sends`; an upgrade changes nothing | 02, 08 | `config_test`, `waiting_cli_test` |
| 6 whole, or what changed, or not approvable | 02, 12, 13, 16, 17 | `waiting_page_test`, `wf_hook_helper_test` |
| 7 out of date | 14, 15 | `hooks_trust_decline_test` |
| 9 public repositories | 16 | `adapter_github_test` |
| 10 edited posts | 14, 15, 16, 17 | `hooks_trust_approve_test`, adapter tests |
| 11 👎 declines | 15, 16, 17 | `hooks_trust_decline_test` |
| 13 trusting in wf starts them | 09, 11 | `trust_test`, `tui_trust_test` |
| 15 seven days | 09, 13 | `hooks_trust_test` |
| 17 a repeat is turned away once | 10 | `waiting_cli_test` |
| 18 the same code in two projects | 09, 14 | `hooks_trust_approve_test` |

## Prerequisites

| What | For | Status |
|---|---|---|
| No new gem, tool or service | all | `gh` and `fizzy` as inbox hooks use them |
| GitHub says when an issue or comment was last edited, and a reaction doesn't change it | 16 | **assumption**; settled by its smoke test. Without it the text alone is compared, and an edit put back in time isn't seen |
| Fizzy shows code exactly, blank lines included | 06, 17 | **assumption**; settled in 06. Without it there are no trust requests on Fizzy (17 is cut) |
| A throwaway private GitHub repository and Fizzy board | smoke tests | as for inbox hooks |

## Calibration

`team norm: not established`, as in the last cycles: work lands by merging branches, not PRs. Sizes are bottom-up × 1.5. Recompute after 01 to 03, and re-estimate 08, 09, 13, which sit near the limit and each name their split.

## Risks

| Risk | Slices | What's done |
|---|---|---|
| 01 misses something trust needs, and two lanes edit `pass.rb` | 01, 04, 13 | its interface was written against both; `update` and `reading` are there for trust. 04 proves it before 13 starts |
| Protocol 2 turns out wrong once real adapters meet it | 02, 05, 06 | 05 and 06 come at once after it; nothing is released before 07 |
| A run starts twice | 09, 14 | P4; tests with two starters at once |
| Not all of the code is shown, or it hides something | 12, 16, 17 | whole or refused; `Visible`; literal blocks; the react comment last; 18 |
| The post check cries wolf (a service reformats text), and requests are resent for ever | 16, 17 | compared with what the service itself said after posting; the fingerprint's test on the real service before 18 |
| An approved run lacks something in the daemon's environment that the asker's had | 09 | accepted in the pitch; a failure is said in the closing comment |
| Trust leaks into the steps release | 08 | P6; `sends = ["trust"]` is refused until 08 |

## Release

- **0.9.0, steps,** offered after 07. **0.10.0, trust,** offered after 19. Each its own version commit; neither needs a `skill/wf-migrate` page, as no workflow changes.
- Ask the owner each time; don't tag or push without their go-ahead.

## Slice audit

- **Minimal:** every slice traces to a pitch decision. Left out, as the pitch says: waiting runs in `wf inbox`, any command to drop one, taking trust back, other kinds.
- **Sufficient:** `Actions::Answer.call`'s callers (`lib/wf/answer.rb:56`, the TUI) pass nothing new. `Trust#trust!`'s callers are `wf trust` (09), the TUI (11) and the 👍 (14). `Hooks::Hook` is built in `config.rb:222` alone.
- **Right-sized:** every code slice ≤ 200 by estimate.
- **Order:** steps can ship with no trust code on the branch. Fizzy's trust requests can be dropped at any time.

## Departures from the draft-slices procedure

- **Layout and lanes** as this repository's cycles: `cycles/` (now `cycles/archive/trust-and-step-hooks/`), `Status:` lines, parallel lanes, at the owner's request.
- **01 is preparatory** and shows the owner nothing: asked for, so steps and trust don't collide. Its check is a test.
- **No stress-test review** (`pitches/.reviews/`): the owner approved the pitch outright. Recorded as an exception, not a passed review.
- **07, 18 and 19** are checkpoints kept as slices, so `bin/cycle` stops at them.
