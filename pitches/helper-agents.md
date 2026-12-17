---
status: pitched
pitched: 2026-12-17
approved: ~ (open questions answered 2026-12-17)
started: ~
completed: ~
audited: ~
slices: ~
---

# Helper agents: an agent asks another agent for help without ending its step

An agent working a step often hits a question another agent is better placed to answer: a second opinion from a different model, a focused look at a library, a small piece of work done alongside. It should be able to call on a helper the workflow allows, get the helper's report back in its own tab, and carry on, with the helper's part recorded in the run's log like everything else.

**Job:** When an agent in a step needs research, a second opinion or a side task done by another role, the owner who wrote the workflow wants that agent to call on a helper the workflow allows and get its report back without ending the step, so the step's work stays in one turn and the run's log shows who did what.

**Done when:** The owner runs a workflow whose `build` step allows `:researcher` as a helper. The builder agent runs `wf consult researcher "<request>"`, the researcher's tab gets the request, and its report is typed into the builder's tab. The builder then finishes with `wf done`. `wf show <run>` lists the helper call under `build`: who asked, which helper, the request and the report. `build` has one entry. A call to a role the step doesn't allow is refused and nothing is recorded.

## Problem

**An agent can only ask the owner.** While its step is open, an agent can `wf ask` the owner, `wf post` and report, and nothing else (`lib/wf/cli.rb:82`–`84`, `lib/wf/write_path.rb:83`). Another role in the same workflow, even one on a different model chosen for exactly this kind of question, can't be reached.

**The workaround ends the step.** A workflow can give the agent an exit such as `consult`, run the helper as its own step, and send the agent back. The agent's tab is reused and shown only what it hasn't seen (`lib/wf/runner.rb:536`, `lib/wf/runner.rb:596`). But every call is a new entry of the step, so it counts toward `max_step_entries` (default 5, `lib/wf/runner.rb:362`) and is written into the workflow's Ruby as a loop. The agent also has to stop its work to make the call.

**The other workaround leaves no record.** An agent CLI's own subagents (Claude Code's Task tool, for example) work, but wf never sees them. Nothing in the run's log shows they ran, what they were asked or what they said, and the workflow can't limit them.

## Why it matters

| Claim | Observed / assumed | Source |
|---|---|---|
| The owner wants workflows to offer helpers that agents can call | observed (one request) | owner, 2026-12-17 |
| Builders and reviewers on different models are already a goal | observed | ROADMAP, "Ship iterations reliably" (two agents on different models) |
| The exit-loop workaround uses up the step cap | observed | `lib/wf/runner.rb:362` |
| Agents already use their CLI's own subagents, unrecorded | assumed | unknown; count how often in real runs' agent transcripts |
| How often real steps would call a helper | assumed | unknown; dogfood on `fix` with a researcher helper |

## What the code shows

- Agents are declared at the top level (`agent :name, launch:`) and run steps by `by:` (`lib/wf/dsl.rb:105`, `lib/wf/run_context.rb:16`).
- Each role has one tab per run, reused by its later steps (`lib/wf/runner.rb:536`).
- While an agent's turn is open, the runner follows that one tab: reports, questions, answers delivered when the agent is idle, detach and stop (`lib/wf/executors/agent.rb:161`–`200`).
- A run has at most one open question, and the answer is typed in when the agent is idle (`lib/wf/write_path.rb:99`, `lib/wf/executors/agent.rb:179`).
- The turn prompt tells the agent about `wf ask` (`lib/wf/render.rb:43`).
- Limits are set per run with `limits` (`lib/wf/run_context.rb:90`).
- The workflow's Ruby only sees steps and their results, so on `wf resume` a call made inside a step doesn't change replay (`lib/wf/run_context.rb:32`).

## Appetite

One cycle (M), proposed. It would be small on its own. It's sized one up because it lets one agent start another's turn in the run's worktree, which is a security question. The scope is one helper call at a time, made from inside a step, to a role the step allows, with its report returned to the agent that asked and recorded in the log.

## Solution

### 1. A step says which helpers it allows

```ruby
step :build, by: :builder, helpers: [:researcher, :reviewer]
```

Each helper must be an `agent` the workflow declares, and not the step's own `by:`. Anything else is refused when the workflow loads, with the file and line. A step with no `helpers:` allows none, so existing workflows are unchanged. The turn prompt lists the helpers allowed and how to call them; with none allowed, it doesn't mention helpers.

### 2. The agent calls one

```
$ wf consult researcher "Does rugged 1.x still support Ruby 3.3? Cite the changelog."
c-41d2
```

The call is recorded, and the helper's tab (opened if it isn't open yet, reused if it is) gets the request, along with the step and the agent that asked. The asking agent can keep working, as it can after `wf ask`.

It's refused with nothing recorded when:
- the role isn't one the step allows;
- a question or another helper call is already open in the step;
- the step's helper calls have reached the limit (5 per step entry by default; `limits max_consults:` changes it);
- it comes from a helper, or from a script.

### 3. The helper reports and the report comes back

The helper finishes with `wf done "<report>"` or `wf blocked "<why>"`, as in a step. A helper can change files in the run's worktree; that's how it does work as well as answering. When the asking agent is idle, its tab gets the report, introduced with who it came from and whether the helper was done or blocked. A long report arrives as its opening lines and a path, as step results do today. The helper's tab stays open for the run, so the helper keeps what it learned for a later call.

### 4. The log and `wf show`

Each call is recorded under the step it was made from: who asked, the helper, the request, the report and the outcome. `wf show` lists them there:

```
build  builder  done
  consult c-41d2  researcher  done  "rugged 1.x supports 3.3 from 1.7 (CHANGELOG …)"
```

### 5. When a run stops, detaches or crashes

- **Stop:** `wf daemon stop` waits for an open helper call to finish before the step pauses, the way it treats an unanswered question.
- **Detach:** an open helper call stays open and the daemon's runner carries it on.
- **Crash:** on `wf resume` or recovery after a crash, an open helper call is closed as lost. The asking agent is told and can call again.

## Rabbit Holes

- **Helpers in parallel.** Several open calls mean following several tabs during one turn and reports arriving in any order. One at a time first.
- **Adopting a helper's tab after a crash.** Closing the call as lost is honest and small; adopting both tabs together is a later pitch.
- **Helpers that call helpers.** This turns one step into a tree with no clear limit. A helper reports or says it's blocked, and the agent that asked decides.
- **Separating helpers from the worktree.** A helper works in the run's worktree. Keeping it out, or making it read-only, belongs with bounding what agents do (ROADMAP Next #6).

## No Gos

- Doesn't change steps, exits, owner steps or how a workflow's Ruby routes.
- Doesn't let scripts or the owner call helpers.
- Doesn't add a TUI view, inbox entry or hook for helper calls.
- Doesn't record or limit an agent CLI's own subagents.
- Doesn't change runs whose workflows don't name `helpers:`.

## Risks

- **Two tabs at once.** Following the helper's tab while the asking agent's turn is still open is new to the runner. Stop and come back if it needs more than one call followed at a time, or a change to how a step's turn ends.
- **Both agents in one worktree.** The asking agent and its helper can edit the same files. Stop if dogfooding shows clashes on most calls.
- **The step cap no longer counts all the work.** Helpers add turns that `max_step_entries` doesn't see. `max_consults` is the limit on them; stop if it isn't enough to keep a run bounded.

## Decisions

- Decided: a step allows helpers by listing them. Not chosen: every declared agent can be called, because the workflow should limit what an agent can start.
- Decided: an agent can't call its own role. Not chosen: a second tab of the same role, because one tab per role per run (`lib/wf/runner.rb:536`) keeps resume and adoption simple.
- Decided: one open request per step, a question or a helper call. Not chosen: both at once, because the asking agent's tab would have two answers arriving.
- Decided: 5 helper calls per step entry by default, settable. Not chosen: no limit, because runs are bounded by default (`max_step_entries`).
- Decided: a helper can't call helpers or ask the owner. Not chosen: helpers use `wf ask`, because the owner would get questions from an agent the run didn't put on a step.
- Decided: a helper call open at a crash is closed as lost. Not chosen: adopting it, cut to a later pitch.

## Owner's decisions

The owner took the proposed answers on 2026-12-17:

1. **The command is `wf consult <role> "<request>"`.** Not `wf ask --agent`, because `wf ask` means the owner, with its own rules, inbox and hooks.
2. **The asking agent keeps working after a call**, as after `wf ask`, and the report is typed in when it's idle. Not a call that waits, which would hold the agent for the helper's whole turn.
3. **A helper can change files in the run's worktree.** Making helpers read-only waits for bounding what agents do (ROADMAP Next #6), since nothing in wf could enforce it today.

## Cut to fit

- Helpers in parallel → later pitch
- Adopting an open helper call after a crash → later pitch
- TUI view of helper calls → follow-up
- Helpers calling helpers → dropped
- Helper calls through hooks → dropped

Shaped from: session request, 2026-12-17, "optional sub agents for a step, launched on demand"
