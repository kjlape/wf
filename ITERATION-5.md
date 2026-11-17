# Iteration 5: control flow in plain Ruby, and a human collaborator

Status: built (AT-7 passes). The real dogfood run with the owner answering is left to the owner. Written 2026-11-17 after iteration 4 (`ac6a9ac`). Rewritten the same day twice, after the owner set the direction and the target below.

## Direction and target (owner, 2026-11-17)

- **As little DSL as possible.** If we wanted static checks, we would write workflows in YAML. Ruby lets us build a small, tight set of tools for any workflow that passes work between collaborators: agents, deterministic scripts and humans, all behind one interface. See how far plain Ruby gets, then decide what is worth making first-class.
- **The target is a human in the loop through a TUI.** The workflow can ask an authorized human for something, whoever is really asking (a script, an agent, or another human), and the human answers through an MVP TUI that identifies them. The answers become owner-authored events in the log. From there, iterate quickly on the TUI ↔ workflow integration.
- **Ahead-of-time facts are declared at the top of the file.** Anything the runner must know before the block runs (agents, humans, verifiable scripts, worktree, mux) is a top-level declaration. Everything else is Ruby inside the block.
- **Dogfood now.** `workflow.rb` and `bin/test` at the repo root run wf on itself: build, then `rake test`, then review, in a per-run worktree.

This replaces part of the brief:
- Seam 2 (transitions as an edge table).
- The `on`/`requires:`/`judge` shapes in §5.1 and §12.
- The reachability and path-to-end checks in §5.3.
- The roadmap order in §13. Owner answers (old iteration 7) come next, and the TUI follows in iteration 6.

It keeps the log as the truth, the authority rule, recorded resolution (seam 6), and the hardening ladder.

## Goal

- **The workflow block runs at run time, as plain Ruby.** `step` is the one primitive. It asks a collaborator to do something, waits for the recorded result, and returns it as a value. Sequence, loops and branches are ordinary Ruby.
- **A human is a collaborator.** `human :owner` declares one, and `step …, by: :owner` asks them. Their answer is a `step.reported` authored by `owner` and signed with their key. `wf answer` is the first client, and the TUI (iteration 6) is the second.
- **Owner events are signed** (an owner decision): an ed25519 key under the user-level state directory. The projection ignores an unsigned or wrongly signed `owner` event and records it as an anomaly.

Done when **AT-7 passes**: the owner sends the work back once, then approves it.

## What a workflow looks like

The hello-world file and the workflow files of AT-1 to AT-4 and AT-6 do not change. A list of `step` calls was already a sequence of statements. Now Ruby runs them in order.

AT-7:

```ruby
agent :dev,      launch: "claude"
agent :reviewer, launch: "claude"
human :owner

workflow :fix do
  loop do
    step :build,  by: :dev,      prompt: "Implement the request."
    step :review, by: :reviewer, prompt: "Review the change for correctness."
    ok = step :approve, by: :owner, prompt: "Ship it, or send it back?", exits: [:approve, :changes]
    break if ok.exit == :approve
  end
end
```

On a bounce, dev's next prompt carries the owner's text under `## Earlier steps` (iteration 4).

**Anyone can ask the human, through the workflow.** An agent asks by finishing its turn with an exit the Ruby routes, and a script asks through its exit code:

```ruby
r = step :build, by: :dev, prompt: "…", exits: [:done, :question]
while r.exit == :question
  a = step :answer, by: :owner, prompt: r.text
  r = step :build, by: :dev, prompt: "The owner answered: #{a.text}", exits: [:done, :question]
end
```

That needs no new agent-facing command. A blocking `wf ask` in the middle of a turn is deferred, because Claude's Bash tool times out on long-running commands and that case needs its own design.

### The rules `step` follows

- `step name, by:, prompt:, exits:, turn_timeout:` returns `Result(step, exit, text)`. `exit` is a Symbol, and `text` is the result text read back from its blob.
- `exits:` lists the outcomes your Ruby handles. Any other outcome ends the run `blocked` with reason `exit_<exit>`, exactly as today. So `failed` from a script, or `blocked` from an agent, still halts unless you ask for it. The default is `[:done]`. Agents and humans are always offered `blocked` as well.
- When the block returns, the run ends `done`. The transition is simply the next `step` call that Ruby makes.
- Every step call appends `step.entered{from, to, trigger, cause_ref, …}`, the same event as today. That event is the recorded decision. Replays read it and never re-run the Ruby to find out what happened.
- A step name may repeat. `## Earlier steps` lists every completed entry.
- Errors in a `step` call still name the file and line, but they surface when the call runs. The owner accepted this trade-off.

### A human step

- It has no tab. The runner appends `turn.started{role: owner, turn, prompt_ref}`: the prompt is the question the human sees. Then it polls the log for an accepted owner `step.reported`. There is no timeout, because the owner is the one who decides.
- While it waits, the runner prints `wf: waiting for owner: wf answer <exit> "<text>"`, so the CLI is usable before the TUI exists.
- `wf answer [--run <id>] <exit> [text]` signs and appends `step.reported`, authored `owner`, for the open human step. It applies the write path's checks (exit codes 64 to 68) and adds one more: the key must be the one bound to the run.

### Owner identity

- `wf owner init` creates an ed25519 key pair under `$XDG_STATE_HOME/wf/owner/`. The private key is mode 0600 and never goes into the repo or the run directory.
- At bind, a workflow that declares `human :owner` records the owner's public key in a new runner event, `principal.bound{role: owner, key_id, public_key}`. That is recorded resolution: replays verify against the key in the log, not against whatever is on disk later. Workflows without a human do not emit it, so AT-1 to AT-6 do not change.
- The signed bytes are the canonical JSON of the envelope, with `seq` and `ts` assigned and without `sig`. Signing happens inside `Store#append`, under the append lock, through a signer callback, because `seq` is assigned there.
- **Verification sits outside the fold.** Brief §3.14 keeps the projection plain Ruby with no C extensions, and ed25519 needs OpenSSL. So a separate `Wf::Signatures.verified(events)` returns the seqs whose signatures check, and `fold` takes that set as an input. The fold stays pure, and a native app can bring its own verifier.
- Threat model, stated plainly: this stops confused agents, `wf post` forgeries, and direct appends to the log. It does not stop a determined agent running as the same Unix user, unless the harness denies it the key path. A key that needs a hardware touch or an agent's confirmation can come later. It changes where the key is stored, not the event shape.

## What changes in the core

1. **Drop `WF_STEP`** (iteration 4, decision D). Iteration 5 needs it, because one role now performs different steps in a row.
2. **Authority reads only the log.** The role is the open turn's `turn.started.role`. The exits are `step.entered.exits`, recorded only when they differ from the default, so AT-1 to AT-6's events do not change. The fold becomes `fold(events, verified:)` and no longer takes the definition (this retires LEAKS #1 and #2). `wf status` and the write path stop loading the workflow.
3. **The workflow block runs at run time.** Loading evaluates the top-level declarations (`agent`, `human`, `worktree`, `mux`, and scripts, see decision A) and keeps each workflow's block unevaluated. The runner `instance_exec`s the block against a run context whose `step` executes. `limits` applies from the point where it is called.
4. **Executors:** agent and script as today, plus `Executors::Human`. `step` dispatches on what `by:` names.
5. **Event changes:**
   - New: `principal.bound`.
   - New, only when used: `step.entered.exits`, and `key_id`/`sig` on owner events.
   - The authority rule gains owner-authored `step.reported`. It is accepted when it carries a valid signature from the bound key and the open turn belongs to a human role.

## Decisions for the owner

### A. Where scripts are declared, so they can still be pinned (blocking; changes AT-5)

Pinning hashes the files a `run:` string names at run start. Once the block runs at run time, an inline `step :verify, by: :script, run: "bin/test"` is not seen until it runs.

- **(a) Recommended. Scripts become declared collaborators, like agents and humans.** Write `script :tests, run: "bin/test"` at the top level, then `step :verify, by: :tests`. Files are pinned at run start, as they are today. AT-5's `workflow.rb` changes by two lines, and its `script.pinned` payload changes from `step: verify` to `script: tests`. The dogfood `workflow.rb` changes the same way. Under brief rule 4, this needs your agreement.
- **(b) Keep `by: :script, run:` inline, and pin lazily.** At step time, compare each named file against the commit the run started from. That needs git, and `script.pinned` moves later in AT-5.
- **(c) Keep it inline, and find `run:` literals by parsing `workflow.rb` with Prism.** AT-5 stays unchanged, but the result is brittle.

Owner: (a). The general rule: anything that needs to be known ahead of time, such as verifiable scripts, is declared at the top of the file. Agreed to change AT-5's `workflow.rb` and its `script.pinned` payload to match.

### B. The author string for humans (non-blocking)

Recommendation: `owner` for `human :owner`, as brief §6.1 already allows. A second human would be `human:<name>`. For now, a workflow may declare only one human, `:owner`.

Owner:

### C. What the run's `result` means (non-blocking)

`result` is the last accepted report's text. In AT-7 that is the owner's approval text, not the work. Recommendation: leave it as it is for now. A workflow can name its result later, once something reads it.

Owner:

### D. Runaway loops and replay (non-blocking; note only)

- An unbounded `loop` bounces until the owner approves or presses Ctrl-C. With a human in the loop, that is fine. `halt` (ending the run blocked from Ruby) waits until a workflow needs it.
- A run is not resumed after the runner dies. If resuming arrives later, the block must branch only on step results and the run context. This is documented in LEAKS, not enforced.

Owner:

## The AT

`acceptance/007-owner-sends-it-back/`, with the workflow above. The harness creates an owner key in the test's state directory. The harness gains an `owner:` script. When an owner turn opens, it plays the next entry, whose `post: {as: owner, …}` goes through `wf answer`'s write path in-process and signs with the test key.

```yaml
roles:
  dev:
    on_prompt:
      - [ {status: busy}, {post: {exit: done, text: "Added the button."}}, {status: idle} ]
      - [ {status: busy}, {post: {exit: done, text: "Renamed copyBtn."}}, {status: idle} ]
  reviewer:
    on_prompt:
      - [ {status: busy}, {post: {exit: done, text: "Looks fine."}}, {status: idle} ]
      - [ {status: busy}, {post: {exit: done, text: "Looks fine."}}, {status: idle} ]
owner:            # no tab and no adapter call: the harness watches the log on each tick,
  on_turn:        # and plays the next entry when an owner turn opens
    - [ {wait: 2}, {post: {as: owner, exit: changes, text: "Rename copyBtn to copyButton."}} ]
    - [ {post: {as: owner, exit: approve, text: "Ship it."}} ]
```

Expected events, abridged:

```
workflow.bound, run.started, principal.bound (owner, key_id)
step.entered   start → build        … dev turn …   step.reported build done
step.entered   build → review       … reviewer …   step.reported review done
step.entered   review → approve (exits: [approve, changes, blocked])
turn.started   role owner, prompt "Ship it, or send it back?"
step.reported  [owner, signed] changes "Rename copyBtn to copyButton."
turn.ended
step.entered   approve → build, trigger changes                 ← the bounce
               … dev's tab reused; Earlier steps lists the owner's text …
step.entered   build → review … step.entered review → approve
step.reported  [owner, signed] approve "Ship it."
step.entered   approve → done, trigger approve
run.ended      done
```

### Unit tests (not ATs)

- `WF_STEP` is gone. One role performs two different steps in a row.
- The projection folds every existing AT's log without the definition and gives the same state as before.
- Signing:
  - An owner `step.reported` with no `sig`, a bad `sig`, or a key other than the bound one is inert and recorded as an anomaly.
  - An agent cannot post as owner: `wf post` never accepts `author`, and `wf answer` without the key exits 64.
  - The signature covers `seq`, so a replayed copy of the event at another seq fails.
- `wf answer` rejects an exit the step was not offered with 65, and an answer when no human step is open with 67.
- An exit the call did not list ends the run blocked. A listed one is returned to Ruby.
- A Ruby error in the block ends the run `error`, and the reason names the file and line.
- A workflow block is not run at load time.

## Out of scope

- The TUI: iteration 6.
- A blocking `wf ask` in the middle of a turn, `halt`, round limits, and more than one human.
- Hardware or agent-held keys.
- First-class `judge` or `Result` helpers, until hand-written ones have been seen in real workflows.
- Resuming a run after the runner dies.

## Work order

1. Drop `WF_STEP`. AT-1 to AT-6 must pass unchanged.
2. Make authority read only the log (`fold(events, verified:)`, `step.entered.exits`). AT-1 to AT-6 must pass unchanged.
3. Run the workflow block at run time (`step` returns a `Result`, plus the `exits:` rule). Then decision A for scripts. AT-5 changes only as decision A says. Update the dogfood `workflow.rb` to match.
4. Owner identity: `wf owner init`, the signer in `Store#append`, `Wf::Signatures`, `principal.bound`.
5. `human`, `Executors::Human`, and `wf answer`.
6. Write AT-7 and get it to pass. Then the unit tests above.
7. A real dogfood run, with the owner answering through `wf answer`.
8. Update README, DECISIONS and LEAKS, including which parts of the brief this direction replaced. Stop and report.
