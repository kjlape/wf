---
status: pitched
pitched: 2026-12-17
approved: ~
started: ~
completed: ~
audited: ~
slices: ~
---

# Critical paths: changes to a project's critical files are rare, deliberate and easy to review

**Job:** When an agent builds a change in a project wf runs, the owner wants the project's critical files touched only when the work needs it, in one batch they can read whole, so they can trust that a stray or scattered edit to those files never ships after an ordinary review.

## Fields

- **Budget:** about 3 days across all steps (proposed); step 1 is about a day
- **Sensitive:** security: these files are the delivery gate and what bounds agents
- **Requested by:** the owner, in a dictated note (due 2026-12-02)
- **Source:** the owner's task list, task 30
- **Depends on:** none

## Why it matters

| Claim | Observed / assumed | Source |
|---|---|---|
| The owner sees this as wf's next weakness | observed (the owner) | the note: "a real missing feature or weakness and it's the next focus" |
| Today a builder learns it touched the gate only when delivery refuses | observed | `bin/deliver:40`; build prompts at `workflow.rb:92` and `workflow.rb:219` say nothing about it |
| How often runs touch the gate by accident | unknown | count `not delivered: the change touches the delivery gate` refusals in run logs |
| A critical change spread across commits hides why it was made | assumed | the owner's note |

The note's other half (how to plan work into a queue wf pulls from) is already decided: wf records runs, not work, and intake and cycles live in workflows (ROADMAP, the owner, 2026-12-17). It is not shaped here.

## Steps

1. When a builder starts work in this repository, the owner can see it was told which files are critical and how to treat them. **Shaped now, below.**
2. When a project is onboarded and the owner names its critical paths, the workflow the onboarding skill writes warns its builder the same way.
3. When a change does touch critical paths, the owner can see it got a closer review, and that those changes arrived as one batch, before it reaches the owner's gate.

## Out of scope for the whole effort

- No new wf core commands or settings for critical paths: this stays in workflows, and a plugin waits until three workflows share it (ROADMAP Next #4).
- Planning or queueing work in wf (the owner, 2026-12-17).

---

## Step 1: builders in this repository are told which files are the delivery gate before they start

**Serves:** When an agent builds a change in a project wf runs, the owner wants the project's critical files touched only when the work needs it, in one batch they can read whole, so they can trust that a stray or scattered edit to those files never ships after an ordinary review.

**Job:** When a builder agent starts a `fix`, `gated` or `cycle` run in this repository, the owner wants it told up front that `workflow.rb` and `bin/` are the delivery gate, so it leaves them alone unless the request needs them.

**Done when:** the owner starts `wf run fix "<any request>"` in this repository, opens the build step's prompt (`ctrl-o` in the TUI, or `wf show`), and sees `workflow.rb` and `bin/` named as the delivery gate, with: change them only if the request needs it, and then in one commit of their own. A `cycle` run's `build_N` prompt says the same.

### Fields

- **Size:** day (a few hours, bumped because it changes the delivery gate)
- **Budget:** 1 day (proposed)
- **Sensitive:** security: the change is to `workflow.rb`, so it goes through the owner's gate
- **Depends on:** none

### What the code shows

- The gate's paths are written in `bin/deliver:40` and again in `bin/gate-diff`.
- The build prompts are at `workflow.rb:92` (fix, gated) and `workflow.rb:219` (cycle); neither mentions the gate.
- A gate refusal goes to the owner's gate step (`workflow.rb:45-65`).
- Changing `workflow.rb` here is not a wf release: no `VERSION` bump, no migrate note.

### Scope

**In:**
- Every build prompt in this repository's workflows names the gate paths and the two rules above.
- The paths the builder is told match what `bin/deliver` refuses.

**Out:**
- No change to exits, review, delivery or the gate step.
- The reviewer's prompt is unchanged.
- The onboarding skill is unchanged (step 2).

### Spec

- A request that is about the gate ("change `bin/deliver`"): the warning does not stop it; the builder changes the gate and delivery goes to the owner's gate as today.
- Runs already in progress keep their bound workflow; new wording shows in new runs only.

### Decisions

- Decided: the builder is pointed at one list of the gate paths. Not chosen: a third written-out copy of the list, because it can drift from `bin/deliver`.
- Decided: warn, don't block. Not chosen: refusing commits to those paths, because some requests do need to change the gate.
- Decided: this repository's workflow first, then the onboarding skill. Not chosen: the skill first, because it would teach a pattern nobody has used yet.
- Decided: a step on its own, not folded into ROADMAP Next #6 or #7. Not chosen: waiting for the risk policy, because the warning is useful now.

### Risks

- The wording makes builders avoid a change the request needs. Stop and come back if a gate request ends up blocked or asking questions because of it.

### Cut to fit the budget

- A closer review before the owner's gate → step 3.
- The reviewer checking critical changes come as one batch → step 3.
- Planning a queue of work → dropped (already decided).

---

Shaped from: owner task list, task 30
