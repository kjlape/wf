# wf: Walking Skeleton Brief for the Dev Agent

Date: 2026-11-16. Audience: a coding agent starting iteration 1 with no other context. This document is self-contained. Where it says "the owner", that is the human you report to. Do not assume anything is specified that is not written here; when something is missing, make the smallest choice that keeps later iterations cheap, record it in `DECISIONS.md`, and keep going. Stop and report in the cases listed in section 2.

## 0. Summary

Build `wf`: a Ruby gem and CLI that runs a **workflow** (a Ruby file the user writes) by launching AI coding agents in terminal tabs, recording everything as an append-only event log, and moving the workflow through steps when an agent posts a structured result. The first target is a **walking skeleton**: one agent step, end to end, with a deterministic test harness around it. Then iterate, one small step at a time, toward the workflow the owner actually uses.

**Iteration 1 is done when:**
1. The three acceptance tests in section 11 pass against a fake adapter, deterministically, with no sleeping and no network.
2. `wf run` drives a real agent in a real herdr tab through the same code path, and the adapter smoke test passes (section 11.5).
3. `LEAKS.md`, `DECISIONS.md`, and `SPIKES.md` are written (section 15).
4. You have stopped and reported. Do not start iteration 2.

## 1. What this is and why

**Vision.** Adopting `wf` must be dead simple. A user starts with all logic delegated to prompts and LLM judgment, then iterates by refactoring pieces of the workflow into deterministic scripts, without rewriting the workflow. The gem provides structure around agents; it does not make agents smarter.

**The hardening ladder.** Every design choice must keep this path cheap:

| Rung | A step looks like | Who decides |
|---|---|---|
| R0 | agent, free-text result | LLM |
| R1 | agent, typed exits, `judge(...)` guard | LLM, recorded as an event |
| R2 | agent proposes, a script verifies (`requires: covered(:ids)`) | script |
| R3 | `by: :script, run: "bin/x", fallback: :agent` | script, agent on escalate |
| R4 | `by: :script, run: "bin/x"` | script |

Promise: externalizing a decision out of a prompt adds a step and its edges (about five lines), because a workflow cannot harden what it cannot see. Every promotion after that (R1 to R2 to R3 to R4) is a one-line diff of a step's `by:` or a transition's `requires:`. Iteration 1 builds only R0, but you must not close any of the seams in section 12.

**Authority principle (kept even in the skeleton).** Agents *request* transitions; the workflow *decides* them. Only runner-authored events change the run's step or state. An agent-authored event that claims otherwise is inert. Signing is deferred, but the author principal is stamped on every event from day one.

## 2. Rules of engagement

1. **Scope rule: this gem is about workflows, not prompts.** Do not tune prompts. If an agent misbehaves, the answer is more structure (a narrower exit list, a rejection message, a retry), not a better prompt.
2. **Do not relitigate section 3.** Those decisions are made.
3. **Build only what an iteration needs.** Section 13 lists later iterations; do not build ahead of them. Section 12 lists seams to preserve, which means keeping the code shaped so they stay open, not implementing them.
4. **Acceptance tests (ATs) are breadcrumbs.** After each iteration, behavior worth continuing to support is captured as an AT. If an AT fails later, **stop and have the conversation**: report which AT failed, whether the code or the AT should change, and what the failure says about the adoption ramp. Never edit an AT to make it pass without the owner's agreement.
5. **Stop and report (do not push through) when:**
   - an AT fails;
   - the hello-world workflow file (AT-1) would need more than 4 non-blank, non-comment lines;
   - finishing an iteration needs a change to the core (store, projection, runner loop, event types) that the iteration was not supposed to need. Log it in `LEAKS.md` (format in section 15);
   - something in section 3 appears wrong;
   - herdr cannot do something section 10 requires.
6. **Keep a short `DECISIONS.md`.** One line per choice you made where this brief was silent.

## 3. Decisions already made

1. Start at rung 0; grow toward the owner's real workflow one iteration at a time.
2. **Persona-agnostic.** The workflow declares how to launch each agent (a shell command). The gem knows nothing about harnesses (Claude Code, Pi, and so on). Presets live in the user's scaffold, not the gem.
3. **Multiplexer-agnostic, herdr first.** Herdr is a hard requirement for the skeleton because the owner watches running agents in herdr tabs. All terminal contact goes through a small adapter interface (section 10) so tmux or something else can replace it later. A fake adapter is the second implementation from day one.
4. **A turn ends when the agent posts a structured result,** not when its process exits or its screen changes. The agent posts by running a CLI command (`wf done`, `wf blocked`, or `wf post`). MCP and harness extensions are future transports onto the same write path.
5. **Result events start generic:** one type, `step.reported{step, exit, text_ref}`. Finer typed events are added later, additively.
6. **A run is the root.** There is no unit, queue, or proposal concept. Runs are **serial**: a lock on the state directory refuses a second live run.
7. **Signing is deferred.** Stamp the author principal; build no signature code.
8. **Trust.** `workflow.rb` is executable Ruby containing shell launch commands. It is evaluated only after the user ran `wf trust <digest>`. Trust records live in a user-level directory, never in the repo.
9. **`launch:` and `cwd:` may be a string or a callable** (any Ruby). The runner evaluates them at launch time and **records the resolved values** in `session.opened`. Nothing downstream re-evaluates them.
10. **Tabs:** one tab per role per run, labeled `<run>/<role>`, left open when the run ends. Never match a tab by label; record and use `tab_id` and `pane_id`.
11. **`:type` prompt delivery** (type the prompt into the pane) is the default. An `:arg` mode (prompt file interpolated into the launch command) is optional and not needed now.
12. **Herdr agent status** is reliable for the harnesses the owner uses (Claude Code and Pi). Use it as the lifecycle signal. Do not read screen contents to detect completion.
13. **No live-model tests.** All ATs use the fake adapter. The only test that touches herdr is one adapter smoke test with a stub script, not a model.
14. **Projection and store-reading code stays plain Ruby** with minimal stdlib and no C extensions. A native app may embed it later.

## 4. Architecture of the skeleton

Two kinds of process, one shared log.

- **The runner** is the `wf run` process, in the foreground of the user's terminal. It loads and validates the workflow, drives the step, opens agent tabs through the adapter, sends prompts, watches adapter status and the log, and appends runner-authored events.
- **The agent's CLI calls** are short-lived `wf done` / `wf blocked` / `wf post` processes that the agent runs inside its tab. They validate the request and append one agent-authored event to the same log.

```
 user ── wf run fix "…" ──▶ RUNNER ──launch/send_text/status──▶ ADAPTER ──▶ herdr tab ── agent
                               ▲  │                                                     │
                       tails   │  │ appends runner events                               │ runs
                       log     │  ▼                                                     ▼
                           .wf/runs/<run>/events.jsonl  ◀──── wf done "…" (appends agent event)
```

The log is the truth. State is a pure fold over events (section 6.4). The runner never keeps state that cannot be rebuilt from the log, except the live adapter handle.

## 5. The DSL (iteration 1 surface)

Hello-world, the adoption contract (this file must stay at 4 lines):

```ruby
agent :dev, launch: "claude"

workflow :fix do
  step :build, by: :dev, prompt: "Implement the request."
end
```

Run it: `wf run fix "add a copy-to-clipboard button"`.

### 5.1 Constructs to implement now

- `agent :name, launch:, cwd:, prompt_via:`. `launch` required (string or callable returning a string). `cwd` optional (string or callable; default is the directory where `wf run` was invoked). `prompt_via` defaults to `:type`.
- `workflow :name do ... end`.
- `step :name, by:, prompt:, turn_timeout:` inside a workflow. `by:` must name a declared agent. `prompt:` is a string. `turn_timeout:` optional (see 9.3).
- `limits turn_timeout:, no_result_retries:, start_timeout:, settle_timeout:` at workflow level (section 9.3).
- `mux :herdr` (default) or `mux :tmux, session: "..."` at top level. Only `:herdr` and the fake adapter exist now; accept `:tmux` syntactically and fail with a clear "not implemented" error at bind.

Do not implement `on`, `requires:`, `emits:`, `inputs:`, `judge`, `script`, `fallback:`, `session:`, counters, blocks, or `exhausted`. Section 12 explains the shapes they will take.

### 5.2 Loading and trust

1. Read `./workflow.rb` bytes; compute `sha256`.
2. If the digest is not in the user-level trust directory (`$XDG_STATE_HOME/wf/trust/`, default `~/.local/state/wf/trust/`), refuse before evaluating anything: `wf: workflow.rb is not trusted (sha256 <digest>). Review it, then run: wf trust <digest>`.
3. Evaluate the file with `instance_eval` on a DSL object. Freeze the resulting definitions. The digest goes into `workflow.bound`.

### 5.3 Definition-time validation

Fail fast, with the workflow file and line in the message (capture `caller_locations` in each DSL call). For now: every `by:` resolves to a declared agent; every step is reachable; every step has a path to a terminal; `launch:` is present; unknown options raise. The hello-world file must pass.

### 5.4 Default behavior (the kernel supplies these)

| # | Default |
|---|---|
| 1 | Workflow file is `./workflow.rb` |
| 2 | Run state lives in `.wf/` under the directory where `wf run` was invoked; env `WF_STATE_DIR` overrides |
| 3 | Trust records are user-level, never in the repo |
| 4 | `cwd` is the directory where `wf run` was invoked |
| 5 | Adapter is herdr |
| 6 | Tab label is `<run>/<role>`; the run id is a short generated id (injectable generator for tests) |
| 7 | `prompt_via: :type`, typed once adapter status reports the agent idle |
| 8 | The rendered turn is the request, then the step prompt, then the contract (9.4) |
| 9 | An agent step's exits are `done` and `blocked`. `blocked` ends the run as blocked. There is no `ask` or owner answer yet |
| 10 | `done` goes to the next step in declaration order, or ends the run when there is none |
| 11 | `no_result_retries: 2` |
| 12 | `turn_timeout: 30 minutes`, applied only when adapter status is `unknown` |
| 13 | The tab is left open when the run ends |
| 14 | Env contract for the agent process: `WF_STATE_DIR`, `WF_RUN`, `WF_ROLE`, `WF_STEP`, `WF_WORKTREE` (equal to cwd for now); the directory containing `wf` is prepended to `PATH` |
| 15 | A lock on the state directory refuses a second live run: `wf: a run is already live in this directory` |

## 6. Events, authority, projection

### 6.1 Envelope

One JSON object per line. Reserve `key_id` and `sig` (absent for now). Do not build signing.

```json
{"seq": 8, "id": "r-ab12:8", "run": "r-ab12", "ts": "2026-11-16T22:00:00Z",
 "type": "step.reported", "author": "agent:r-ab12/dev", "payload": {…}}
```

- `seq` is per-run, starting at 1, assigned under the append lock.
- `id` is `<run>:<seq>`. References between events (`cause_ref`) use ids.
- `author` is one of `runner`, `owner` (unused now), or `agent:<run>/<role>`.
- Payload fields that would exceed about 4 KB (proposed) go to a blob and are referenced as `<name>_ref` with the blob's sha256.

### 6.2 Event types in the skeleton (10)

| Type | Author | Payload |
|---|---|---|
| `workflow.bound` | runner | `workflow`, `digest` |
| `run.started` | runner | `host`, `pid`, `cause: "start"`, `runner_version`, `request_ref` |
| `step.entered` | runner | `from` (null at start), `to` (a step name or `"done"`), `trigger` (`"start"` or an exit name), `cause_ref`, `guards: []`, `round: 0`, `turn` |
| `session.opened` | runner | `role`, `command` (resolved), `cwd` (resolved), `tab_id`, `pane_id`, `label`, `adopted: false` |
| `agent.signaled` | runner | `role`, `signal` (`idle` \| `busy` \| `exit`). Recorded on status **edges** only |
| `turn.started` | runner | `role`, `turn` (1-based within the step), `round: 0`, `prompt_ref` |
| `step.reported` | **agent** | `step`, `exit` (`done` \| `blocked`), `text_ref` |
| `turn.ended` | runner | `role`, `turn`, `outcome` (`reported` \| `no_result` \| `error`), `message?` (at most 300 chars) |
| `run.ended` | runner | `cause` (`done` \| `blocked` \| `error`), `reason?`, `rc` |
| `request.rejected` | runner | reserved; not emitted yet |

`run.ended.reason` values now: `exit_blocked` (the agent posted `blocked`), `no_result`, `no_ready` (never idle within `start_timeout`), `harness_exited` (process gone).

### 6.3 Authority rule (implement it now)

The projection changes step and run state **only** from runner-authored events. An agent-authored event of any type other than `step.reported` is inert (ignored by the projection and flagged as an anomaly in `wf status`). An agent-authored `step.reported` is accepted only when it names the current step and the author's role is the step's `by:` role. Write a projection test where an agent-authored `step.entered` is ignored.

### 6.4 Projection

A pure function `fold(events) -> state`, no IO, no clock. State for iteration 1:

```ruby
{ state: :running | :done | :blocked, step: "build" | "done", turns: Integer,
  result: text_ref | nil, blocked_reason: String | nil,
  sessions: { "dev" => { tab_id:, pane_id:, status: } }, anomalies: [] }
```

## 7. Store

```
.wf/
  lock                         # flock; held by the live runner
  blobs/<sha256>               # content-addressed, immutable
  runs/<run>/events.jsonl      # append-only
```

- **Append:** open with append mode, take an exclusive `flock`, read the last complete line to get `seq`, write one full line ending in `\n` in a single write, release.
- **Readers ignore a partial final line.**
- **Blobs:** write to a temp file and rename; if the target exists, skip. Size cap 256 KB (proposed); larger is an error.
- The `wf post` path and the runner append through the same `Store#append` and contend on the same lock. Test concurrent appends (several processes, no lost or interleaved lines).
- Inject a `Clock` (`now`, `sleep`) and an id generator. Nothing in the store, projection, or runner may call `Time.now` or `sleep` directly.

## 8. The `wf` CLI

| Command | Purpose |
|---|---|
| `wf run <workflow> <request>` | Validate, bind, and run. Runs in the foreground until the run ends |
| `wf trust <digest>` | Record trust for a workflow digest |
| `wf done [text]` | Agent: report success for the current step (text from the argument, or stdin if omitted) |
| `wf blocked [text]` | Agent: report that the step cannot proceed |
| `wf post step.reported exit=<exit> [text]` | The generic write path; `done` and `blocked` are aliases for it |
| `wf status [run]` | Read-only projection of the latest (or named) run |
| `wf events [run]` | Read-only dump of the log |

### 8.1 The write path (`wf post` and its aliases)

Checks run in this order. Exit codes are fixed:

| Code | Check |
|---|---|
| 64 | Env contract missing (`WF_STATE_DIR`, `WF_RUN`, `WF_ROLE`, `WF_STEP`) |
| 65 | `exit` not in the current step's declared exits, or the type is not `step.reported` |
| 66 | Shape invalid (missing or unknown fields; text over the blob cap) |
| 67 | State invalid: run not live, `WF_STEP` is not the current step, the author role does not match the step's `by:`, or a result was already accepted for this turn |
| 68 | Store failure |
| 0 | Appended; print the event id |

The CLI stamps `author` from env. It never accepts `author`, `step`, or `round` from the caller. Rejections record nothing. Error text is written for the agent:

```
wf: exit "maybe" is not allowed in step "build". Allowed: done, blocked.
wf: nothing was recorded. Run one of: wf done "<summary>"  |  wf blocked "<why>"
```
```
wf: step "build" is not accepting a result right now (the run is in step "done").
wf: nothing was recorded. Do not retry.
```

The CLI checks state validity by dry-running the event through the projection; the projection stays the judge. A race between the check and the append is the runner's problem later (`request.rejected`); do not solve it now.

## 9. The runner

### 9.1 Run start

1. Acquire the state-dir lock (else exit with the message in default 15).
2. Load, trust-check, and validate the workflow (section 5).
3. Append `workflow.bound`, store the request as a blob, append `run.started`, append `step.entered{from: null, to: <first step>, trigger: "start", cause_ref: <workflow.bound id>, turn: 0}`.

### 9.2 Executing an agent step

1. **Launch.** Resolve `launch:` and `cwd:` (call them if callables). Call `adapter.launch(command:, env:, cwd:, label:)`. Append `session.opened` with the resolved values and the handle ids.
2. **Wait for ready.** Poll `adapter.status`. Append `agent.signaled` on each change. If the agent is not idle within `start_timeout`, end the run `blocked`, reason `no_ready`.
3. **Turn loop** (turn number starts at 1):
   - Render the prompt (9.4), store it as a blob, append `turn.started`, call `adapter.send_text`.
   - Each poll: record status edges; check the log for an accepted `step.reported` for this step; check `adapter.alive?`.
   - **Result posted:** wait for the agent to go idle (bounded by `settle_timeout`; skipped when status is `unknown`), then append `turn.ended{outcome: reported}`.
   - **Idle edge with no result:** read the log once more (the post may land just after the edge), then append `turn.ended{outcome: no_result}`.
   - **Status `unknown` and `turn_timeout` elapsed:** append `turn.ended{outcome: no_result}`.
   - **Process gone:** end the run `blocked`, reason `harness_exited`.
   - **No result and retries left** (`no_result_retries`): start the next turn with the reminder prompt. Otherwise end the run `blocked`, reason `no_result`.
4. **Transition.** `done` appends `step.entered` to the next step, or to `"done"` followed by `run.ended{cause: done, rc: 0}` when there is none. `blocked` appends `run.ended{cause: blocked, reason: exit_blocked, rc: 1}`.

With herdr status working there is **no turn bound** in the skeleton: a busy agent is never timed out. The owner watches the tab. Stall detection and a run cap come later.

### 9.3 Limits (all configurable)

| Limit | Default | Status | Notes |
|---|---|---|---|
| `no_result_retries` | 2 | decided | Re-prompts after a turn with no result, before blocking |
| `turn_timeout` | 30 min | decided | Applies only when adapter status is `unknown`. Settable at workflow level and per step (`step :build, ..., turn_timeout: 2.hours`) for routinely slow turns |
| `start_timeout` | 60 s | proposed | Launch to first idle |
| `settle_timeout` | 120 s | proposed | Report to idle |
| poll interval | 1 s | proposed | The fake adapter and fake clock replace this with one tick per poll |

At bind, warn when the adapter reports status `unknown` and no `turn_timeout` is set explicitly.

### 9.4 Prompt rendering

The rendered turn is generated from the step declaration so the protocol text never drifts from the workflow. Initial template (you may reword it; ATs only check that it *contains* the pieces):

```
## Request
<request text>

## Your task (step: build)
<step prompt>

## How to finish
When you are done, run:  wf done "<one-paragraph summary>"
If you cannot proceed, run:  wf blocked "<why>"
Run exactly one of these, then stop.
```

Reminder prompt for a retry turn: `You have not reported a result for step "build". Run wf done "<summary>" or wf blocked "<why>".` The list of commands comes from the step's declared exits.

## 10. Adapters

```ruby
class Adapter
  Handle = Struct.new(:tab_id, :pane_id)

  def capabilities          = []           # any of :status, :group, :notify, :read
  def launch(command:, env:, cwd:, label:)  # => Handle; env values are non-secret
  def send_text(handle, text)               # paste-aware; the agent receives it as one prompt
  def alive?(handle)                        # true while the launched command's process runs,
                                            # not merely while the pane exists
  def close(handle)
  def status(handle)                        # optional: :busy | :idle | :unknown
end
```

Optional and not needed now: `group` or `parent` (nested layout), `notify`, `read` (never used for completion).

### 10.1 Fake adapter (build this first)

Plays a script from the AT. Rules for determinism:

- `launch` returns `Handle("fake-tab-1", "fake-pane-1")` and sets status per the script (`status_after_launch`, default `idle`).
- `send_text` consumes the next `on_prompt` entry. The entry is a list of actions, executed **one action per runner poll** so event order is exactly script order.
- Actions: `{status: busy|idle|exit}`, `{post: {exit:, text:}}` (calls the real write path in-process with the real env contract and records its exit code for `expect_post_results`), `{wait: n}` (n empty polls).
- If more prompts arrive than entries, fail the test loudly.
- The runner uses the fake `Clock`; there is no real sleeping.

### 10.2 Herdr adapter

Build it after ATs 1 to 3 pass. Facts from the owner's earlier investigation (verify each against the installed herdr; read `herdr --help` and its docs first):

- Herdr has CLI commands to open tabs, send an agent prompt, report agent status, and inspect a pane's process. Parse its JSON output with a real parser; do not split strings.
- Its prompt command is atomic and paste-aware, but a timeout from it does **not** prove the prompt was not delivered. Confirm delivery by the busy edge or the posted result, not by the command's return.
- Tab and pane ids are stable and never reused; tab labels are not unique (unlabeled tabs are numbered "1", "2", ...). Record ids; never match by label.
- Herdr's own events are not durable, have no replay, and can drop slow readers. Poll; do not depend on a subscription for correctness.
- Check the herdr client and server protocol versions and refuse a mismatch with a clear error (a stale server has been observed).
- A herdr server restart or reboot kills panes; recovery rests on the event log. Do not try to survive it now.
- Agent status for the owner's harnesses (Claude Code and Pi) is reliable. For a command herdr does not recognize it may report nothing; map that to `:unknown`.

### 10.3 tmux (future; do not build)

Mapping exists on paper: `new-window`, `load-buffer` plus `paste-buffer -p` plus `send-keys Enter`, `display-message '#{pane_dead}'` with `remain-on-exit`, `kill-window`; no agent status, so `:unknown`. Keeping `alive?` defined as "process running" and `status` optional is what makes this possible.

> **Built (cycle multiplexers).** The tmux adapter is `lib/wf/adapters/tmux.rb`, and README's "Multiplexers" section says how to use it. SPIKES.md's tmux spike corrects this mapping where marked ⚠ §10.3: there is no `#{pane_dead}` and no `remain-on-exit`. The agent is typed into the window's shell, so the window outlives it, and liveness is whether something other than the shell holds the pane's foreground (`ps -o tpgid=` against `#{pane_pid}`). `display-message -p -t` never checks its target, so existence goes through `list-panes -t`. tmux restores nothing after a reboot and restarts its ids with its server, which this mapping did not cover: each window is tagged with its run (`@wf_run`), and a lost run's session is reopened under its name.

## 11. Acceptance tests

### 11.1 Layout and format

```
acceptance/
  001-hello-world/
    workflow.rb
    script.yml                 # fake agent behavior
    expected_events.yml        # normalized event stream
    expected_projection.yml
    NOTES.md                   # what this AT is a breadcrumb for
```

A test runner (a rake task or a `wf-at` script) executes each AT in a temp directory with the fake adapter, fake clock, and deterministic run-id generator (`RUN`), then compares.

**Normalization before comparing events:** drop `ts`, `id`, `host`, `pid`, `runner_version`; replace `<x>_ref` blob references with the blob's text under the key `<x>` (so `text_ref` compares as `text`); render `cause_ref` as `#<seq>`; render `<run>` as `RUN`. For `prompt`, compare with `prompt_includes: [...]` (the request text, the step prompt, and `wf done`) and never pin the full prompt text.

### 11.2 AT-1: hello-world

`workflow.rb` is the 4-line file from section 5. `script.yml`:

```yaml
status_after_launch: idle
on_prompt:
  - - { status: busy }
    - { post: { exit: done, text: "Added the button." } }
    - { status: idle }
```

Expected events (author in brackets; `runner` unless noted):

| # | Type | Payload (normalized) |
|---|---|---|
| 1 | `workflow.bound` | `workflow: fix`, `digest: <any>` |
| 2 | `run.started` | `cause: start`, `request: "add a copy-to-clipboard button"` |
| 3 | `step.entered` | `from: null`, `to: build`, `trigger: start`, `cause_ref: "#1"`, `guards: []`, `round: 0`, `turn: 0` |
| 4 | `session.opened` | `role: dev`, `command: claude`, `cwd: <test dir>`, `tab_id: fake-tab-1`, `pane_id: fake-pane-1`, `label: RUN/dev`, `adopted: false` |
| 5 | `agent.signaled` | `role: dev`, `signal: idle` |
| 6 | `turn.started` | `role: dev`, `turn: 1`, `round: 0`, `prompt_includes: [add a copy-to-clipboard button, Implement the request., wf done]` |
| 7 | `agent.signaled` | `role: dev`, `signal: busy` |
| 8 | `step.reported` [agent:RUN/dev] | `step: build`, `exit: done`, `text: "Added the button."` |
| 9 | `agent.signaled` | `role: dev`, `signal: idle` |
| 10 | `turn.ended` | `role: dev`, `turn: 1`, `outcome: reported` |
| 11 | `step.entered` | `from: build`, `to: done`, `trigger: done`, `cause_ref: "#8"`, `guards: []`, `round: 0`, `turn: 1` |
| 12 | `run.ended` | `cause: done`, `rc: 0` |

Expected projection: `state: done`, `step: done`, `turns: 1`, `result: "Added the button."`, `blocked_reason: null`, `sessions.dev: {tab_id: fake-tab-1, pane_id: fake-pane-1, status: idle}`, `anomalies: []`.

Also in AT-1: assert the workflow file has at most 4 non-blank, non-comment lines (the hello-world budget).

### 11.3 AT-2: no result, retries exhausted

Same `workflow.rb`. `script.yml`:

```yaml
status_after_launch: idle
on_prompt:
  - [ { status: busy }, { status: idle } ]
  - [ { status: busy }, { status: idle } ]
  - [ { status: busy }, { status: idle } ]
```

Expected: events 1 to 5 as in AT-1, then for each of turns 1, 2, 3: `turn.started` (turns 2 and 3 use the reminder prompt; `prompt_includes: [wf done]`), `agent.signaled busy`, `agent.signaled idle`, `turn.ended{outcome: no_result}`; then `run.ended{cause: blocked, reason: no_result, rc: 1}`. No `step.reported`. Projection: `state: blocked`, `blocked_reason: no_result`, `turns: 3`.

### 11.4 AT-3: rejected post is invisible

Same `workflow.rb`. `script.yml`:

```yaml
status_after_launch: idle
expect_post_results: [65, 0]
on_prompt:
  - - { status: busy }
    - { post: { exit: maybe, text: "?" } }
    - { post: { exit: done, text: "ok" } }
    - { status: idle }
```

Expected events and projection: identical in shape to AT-1 (text `ok`). The rejected post records nothing, so there is no extra event, and `expect_post_results` confirms the fake agent saw 65 then 0.

### 11.5 Unit and adapter tests (not ATs)

- **Store:** concurrent appends from several processes; partial last line ignored; blob dedupe.
- **Projection:** hand-written event streams, including the inert agent-authored `step.entered`.
- **Write path:** one test per exit code (64 to 68).
- **DSL:** each definition-time validation error names the file and line.
- **Trust:** an untrusted digest is refused before the file is evaluated.
- **Adapter smoke test (real herdr, no model):** launch a tab running a stub script that calls `wf done "stub"`; assert `step.reported` lands, the run ends `done`, and the tab still exists. Mark it as requiring herdr and skip when herdr is absent.

## 12. Seams to preserve (shape the code so these stay open; do not implement)

1. **Step execution dispatches on the step kind.** `by: :dev` (an agent) is one executor; `by: :script` will be another with the same event contract. Put executor selection behind one interface.
2. **Transitions are an edge table** (trigger, target, guard list, defaults) even though iteration 1 only generates default edges. Evaluation order will be first match in declaration order; an unguarded clause is the default.
3. **A step's exits are a declared vocabulary.** Today it is `done` and `blocked`. Later `emits:` will name typed exits (`listed`, `clean`, ...) with payload schemas. The write path already validates `exit` against the declared vocabulary; keep that the only place exits are checked.
4. **Step inputs.** Later, steps will declare named blob references from earlier events, delivered to agents as file paths, to scripts as JSON, and to guards by reference. Keep blobs content-addressed and keep event payloads free of inline large content.
5. **Judgments are recorded events.** Later, `judge("...")` will be evaluated by the runner (a yes/no follow-up turn typed into the same session, or another agent) and recorded as an event; a guard reads the recorded judgment and never recomputes. Guards and the projection are pure.
6. **Recorded resolution.** Anything the workflow computes at run time (`launch`, `cwd`, later `run:` commands) is evaluated by the runner and recorded; replays read the record.
7. **Author principal in every envelope.** Authority checks live in the projection, not in the CLI.
8. **Adapter capabilities are optional.** The runner must work with `status` absent (the timeout fallback) and with `group`, `notify`, `read` absent.
9. **Agent outputs are stored in full as blobs** from the first iteration, even though nothing reads them yet. Later, candidate scripts will be replayed against logged agent decisions.

## 13. Roadmap (for context only; iteration 1 is the only one in scope)

| # | Adds | Seam it proves | Done when |
|---|---|---|---|
| 1 | One agent step in a herdr tab, log, projection | The skeleton (R0) | Section 0 |
| 2 | A git worktree per run | Git as a module | An AT shows the agent's cwd is a per-run worktree |
| 3 | `verify` as `by: :script` running the project's test command | The script contract: JSON in on stdin, event out on stdout; exit 0 done, 2 escalate, other failed | An AT with a scripted test run |
| 4 | `review` as a second agent, fresh session | Multiple roles, one log | An AT with two tabs |
| 5 | A `judge` guard that bounces review back to build | Recorded judgments, first typed exit | An AT with a judged bounce |
| 6 | Round counter, `exhausted`, a block | Counters and blocks | An AT that exhausts rounds |
| 7 | An owner answer to a block | Authority, and the signing decision | An AT with an owner-authored answer |
| 8 | Gated delivery | Ship approval | An AT with a gated merge |
| 9 | Promote the judge guard to a script | First real hardening | A promotion AT (below) |

**Promotion ATs** (iteration 9 onward) are agreement reports: replay recorded inputs through the old and new version of a step; the output is the list of disagreements, which the owner reviews (fix the script, or accept the narrowing and store the accepted list with the AT).

## 14. Work order for iteration 1

1. Scaffold the gem (working name `wf`, module `Wf`, executable `exe/wf`), test framework (minitest is fine), `Clock`, id generator.
2. Store: envelope, append, read, blobs, locks, with tests.
3. Projection and the authority rule, with tests.
4. DSL, validation with file and line, trust.
5. The write path (`wf post`, `done`, `blocked`), one test per exit code.
6. Runner loop, the fake adapter, and ATs 1 to 3 (section 11).
7. CLI wiring (`run`, `trust`, `status`, `events`).
8. Herdr adapter, the adapter smoke test, and one real run the owner can watch in a herdr tab.
9. Write `LEAKS.md`, `DECISIONS.md`, `SPIKES.md`. Stop and report.

Use Ruby 3.2 or newer (report the version you find). Prefer the standard library: `json`, `optparse`, `digest`, `fileutils`, `yaml`, `minitest`. Add a gem only with a one-line justification in `DECISIONS.md`.

## 15. What to hand back

- **Working code and passing tests.**
- **`LEAKS.md`:** every change to the core that you needed beyond what this brief specified. One entry each: *what you needed*, *why the brief did not cover it*, *what it costs a later iteration*.
- **`DECISIONS.md`:** every choice where the brief was silent, one line each.
- **`SPIKES.md`:** findings on the two herdr questions below, plus anything surprising about herdr's CLI. Do not block AT work on these; do them after ATs 1 to 3 pass.
  1. **Nested sessions.** The owner has seen herdr extensions that run agents in nested herdr sessions, arranged under the workspace in the side panel. Find out how that is done (herdr API or extension). If it fits, it becomes the optional `group` capability; otherwise tabs are fine.
  2. **Workspace discovery.** How the adapter should find the herdr workspace when `wf run` is invoked from inside a herdr pane versus outside one.
- **A short report:** what works, what you chose, any AT you could not make pass and why, and your recommendation for iteration 2.

## 16. Open items (decide only when an iteration needs them)

- Whether trust covers only `workflow.rb` or also the scripts it runs (matters at iteration 3).
- Whether run state lives in the repo (`.wf/`, default) or outside it for per-client isolation.
- tmux flag details, to verify against the installed tmux before any tmux adapter exists.

## 17. Glossary

- **Workflow:** a Ruby file declaring agents and steps.
- **Run:** one execution of a workflow for one request; the root of the log.
- **Step:** a unit of work in a workflow, performed by an agent now and by a script later.
- **Role:** the declared agent name (`:dev`); also the tab's role.
- **Turn:** one prompt sent to an agent within a step and the agent's response to it.
- **Exit:** the named outcome an agent reports for a step (`done`, `blocked`).
- **Event:** one append-only log record. **Blob:** content-addressed stored content referenced by an event.
- **Adapter:** the interface to a terminal multiplexer (herdr now, fake for tests).
- **Principal / author:** who wrote an event: `runner`, `owner`, or `agent:<run>/<role>`.
- **AT:** acceptance test; a breadcrumb for behavior the owner wants to keep supporting.
- **Seam:** a place where a prompt-driven behavior can later be replaced by a script without rewriting the workflow.
