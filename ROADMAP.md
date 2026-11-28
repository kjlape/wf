# Roadmap

Rewritten 2026-11-28, against the owner's goals for wf (first written 2026-11-17, after the TUI MVP cycle). Each cycle is pitched under `pitches/` and planned under `cycles/<name>/`: an overview plus iterations sized for one `wf run fix` (or `wf run gated`). The Next table is in priority order; run it top down, and let dogfooding reorder it. Done cycles move to the Done table, and their plans to `cycles/archive/<name>/`.

## Where wf is going

The workflow wf is for, and where wf stands on each part today:

| Goal | Today |
|---|---|
| **Ingest work** from bugs, maintenance needs, security issues and planned cycles | Not started. Work enters as a typed `wf run` request or a hand-written cycle directory. The personas project catches work (digests, followups, a triage menu) with little structure; wf is to add the structure first, so the automation after it can be trusted |
| **Refine it into units of work** at two levels. An *iteration* is the smallest unit safe to ship: small, tightly scoped and/or feature flagged. A *cycle* is a target end state with scope boundaries, shipped as a series of iterations, the first few of which may only answer questions; it can be canceled at any point. Small work (a tiny bug, a UI refinement, a low-risk dependency bump) is an iteration with no cycle | Conventions only: `pitches/*.md` frontmatter, `cycles/<name>/` files with `Status:` lines, read by `bin/cycle` (a repo helper, not part of wf). Shaping happens in skills outside wf. No record of a work item, its grade, its scope or its cancellation |
| **Iterate on a cycle** until it is complete or canceled | Mostly there: `wf run cycle` picks iterations, asks the owner at checkpoints and on questions, and caps rounds. Stopping a run is not canceling the cycle, and replanning the rest of a cycle is a hand edit nothing records |
| **Ship iterations reliably**, with reviews, QA and the rest done by a mix of agents and people, with a clear history and proof that the right entity made each judgement call | The strongest part: an append-only log, signed owner answers, a trusted `workflow.rb`, an owner-signed gate, a pinned `bin/deliver`, two agents on different models. Runner events are unsigned (LEAKS §17), there is one human role (LEAKS §18), QA is `bin/test`, delivery stops at the merge, and nothing supports feature flags |
| **Script the deterministic parts**, and bound the judgement calls an agent can make | Good progress: script steps, declared exits, `halt`, step caps, `fallback:` (R3), `wf agree`, and one promotion (the review pre-check). Exits bound what an agent concludes, not what it does in its worktree |
| **Evolve the workflow** as the project goes from greenfield, move-fast mode to a mature product where failures are costly | The means exist (plain Ruby, trust digests, the gate, `wf agree`), but no policy: `fix` or `gated` is picked by hand per run, and nothing measures outcomes to say when to tighten |
| **Distribute it peer to peer** (probably iroh), so agents and people connect from their own devices | Not started, but the core fits: a log plus content-addressed blobs, a pure fold any peer can check, ed25519 signatures, collaborators behind one interface. In the way: one writer orders a log under a local `flock`, owner signatures cover the `seq` the store assigns, runner events are unsigned, one owner key on one machine, agents in local herdr tabs, and no Ruby iroh binding (assume a small Rust sidecar) |

**wf's core stays small.** What differs between projects or stages (how a project verifies and ships, its risk policy, QA, intake sources, limits on agents) lives in workflows and their scripts, as plain Ruby. Core holds what no workflow can do alone: recording, trust, signing, finding a project's workflow and state, the ledger, and talking to agents. Reusable blocks come later, as plugins drawn from what real workflows turn out to share (Next, cycle 7). Until then, the overlap between workflows is the evidence for those plugins, so it is expected.

wf records *runs*, not *work*. The middle of the Next table, the work-item ledger, makes cycles and standalone iterations wf's own records, and the rest of the front half of the workflow is built on it. The signing and principals cycles before it are the groundwork both proof and peer to peer need.

## MVP: wf on other projects

The end state for the MVP: wf no longer depends on the specifics of dogfooding this repository. It runs successfully on a range of other projects, from mature, very large client Rails repositories to the small, brand-new Qt apps in `~/Work` that the owner and the owner's kids start all the time (today about 20 qmake or CMake apps, nearly all on `master`, a couple not yet in git).

The MVP is done when the same installed wf has delivered real work on at least:
- this repository;
- a mature client Rails repository;
- a new Qt app in `~/Work`;

without editing wf's own code for any of them.

Where wf is coupled to this repository today:
- **wf is not installed.** It runs from this checkout (`exe/wf`, Ruby from this repository's `mise.toml`); no other project has it on its `PATH`.
- **The only real workflows are this repository's `workflow.rb`.** `fix`, `gated` and `cycle`, the gate on delivery-gate changes, the 3-round cap and the prompts all live in one file, which other projects can only copy.
- **Its scripts are this repository's `bin/`.** `bin/deliver` fast-forwards `master` in the main checkout and treats `workflow.rb` and `bin/` as the gate. `bin/test` runs this repository's suite. `bin/cycle`, `bin/review-precheck` and `bin/gate-diff` know this repository's layout.
- **`master` is written into the prompts** ("rebase onto master", "git diff master...HEAD") and the scripts. wf's `lib/` itself never names a branch.
- **Planning lives in the repository**: `pitches/`, `cycles/`, `ROADMAP.md`. A client repository may not want those files.
- **The agents are fixed**: `claude --model sonnet` and `claude --model opus`, in herdr tabs.
- **One owner key per user, on one machine.** No other person, such as a kid working on their own app, can answer or approve.

The owner's decisions for the MVP (2026-11-28):
- **Decoupling comes right after hardening and promotion is finished** (Next, cycle 2), so signing, principals, the ledger and the rest are designed against several real projects, not only this one.
- **Where a project's workflow lives depends on the project.** The owner's and the kids' projects hold their workflow in their own repository: the best case for adoption. Clients aren't ready to adopt wf, so their workflows, and the scripts those workflows run, are version-controlled together in one shared repository the owner keeps, outside the client repositories. wf finds a project's workflow in either place, and trust by digest works the same for both.
- **State and planning live outside the repository**, as personas keeps them (`~/.local/state/personas/<org>/<repo>/`): runs, logs and blobs, and for client projects the planning too. Nothing from wf lands in a client repository.
- **Delivery is chosen per project**: fast-forward the default branch (this repository, the kids' apps), or push a branch and open a PR that waits on CI (client repositories). Personas already does both.
- **The owner answers and approves every run in the MVP**, the kids' apps included. Kids ask for work and watch it happen; their own keys and roles come with the principals cycle.
- **Verify is whatever the project's workflow names.** For a Qt app with no tests, that's a build and launch smoke test: qmake or CMake, then make, succeed, and the binary starts offscreen and stays up without crashing until it's closed. It's a script in that project's workflow, not part of wf.
- **Adoption goes through an onboarding skill, not through core.** `wf skill` ships a document for coding agents that has an agent read the project, ask the owner where the workflow should live (in the project's repository or an external one), how it ships and who approves, then write the workflow and its scripts there and check them. wf ships no general workflows or project templates.
- **Agents are any CLI, set per project.** `launch:` is already a command string. The MVP proves it with at least one agent other than claude (codex or pi), so the builder and the reviewer can come from different vendors, as in personas.
- **Mature client Rails repositories** bring four pressures the MVP handles:
  - Slow test suites: verify runs a focused subset, or waits on the PR's CI instead of running the whole suite locally.
  - Worktree setup cost: a fresh worktree needs gems, credentials, a database and maybe services, so the workflow's first step is the project's setup script. Cleaning up is the one part core may need to help with, since `wf clean` runs outside any run.
  - Client confidentiality: each client's logs, prompts and blobs stay in that client's own state root, never mixed with another client's or with personal projects, and never leave the machine.
  - Their review rules: the client's reviewers and conventions (CODEOWNERS, required approvals) gate the PR, and wf's review is only a check before the people.
  - Review feedback: the owner starts a follow-up run by hand on any PR. Its workflow builds from the PR's head, pushes onto the PR's branch and changes code only; the owner replies to reviewers. Core's part is generic: named run inputs and a worktree base chosen per run. Core knows nothing about PRs.

## Done

| Cycle or iteration | Delivered |
|---|---|
| Iterations 1–5 (`wf-dev-brief.md`, `ITERATION-4.md`, `ITERATION-5.md`) | The walking skeleton, worktrees, script steps, a second agent, plain-Ruby workflows with `step`, `human :owner` and signed owner answers |
| `AUTO-DELIVER.md` | `bin/deliver` and the `fix` / `gated` dogfood workflows |
| `cycles/archive/tui-mvp/` | `wf inbox`, `wf show`, `wf tui` (inbox, answer form, run view, end-to-end test) |
| `cycles/archive/run-limits/` | `halt "<why>"`, `entries(:step)`, the default `max_step_entries` cap (5), and a 3-round cap in the dogfood workflow |
| `cycles/archive/run-lifecycle/` | The lock names its run (`Store#live_run`), agent steps marked `script: false` (LEAKS §17's new-run half), `wf clean`, a live refusal at the gate, and `wf dismiss` |
| `cycles/archive/parallel-runs/` | Several live runs in one state directory: a lock per run (`runs/<run>/lock`, replacing brief rule 6), `wf answer` without `--run` picks the one run waiting on the owner, the TUI's `live <n>`, and `bin/deliver` under a lock reporting `behind:` so a behind run rebases and re-tests (first two-run delivery: r-5308, r-2130) |
| `cycles/archive/ask-the-owner/` | `wf ask` and `wf reply`: an agent asks the owner mid-turn without ending its step, the answer is typed into its tab when idle, and questions show in the inbox and the TUI's reply form (first real one: r-57ce) |
| `cycles/archive/tui-v2/` | The owner's whole loop in the TUI: it says when it is out of date and `R` restarts it, `ctrl-o` reads any prompt in full, `d` dismisses and `c` cleans, `t` reviews and trusts `workflow.rb`, `n` starts a run in its own herdr tab, herdr notifications and `g` to an agent's tab; plus the cycle checkpoint's `done` (01–06 in one run, r-2d68; 07 r-ed28) |
| `cycles/archive/prompt-shaping/` | Prompts that stay small: a reused tab is sent only results it has not seen, a long result is its opening and a path to read (never a silent cut), `step ..., shows: [results]` picks a turn's earlier results, and `workflow.rb` shows review its build and build only what sent it back (01–03 r-1866; 04 r-cc68) |
| `cycles/archive/resume/` | `wf resume <run>`: a stale run replays its workflow's Ruby with each recorded step answered from the log and goes on live from the open step (`diverged` if the Ruby asks for another), adopts an open agent tab or opens a new one, reruns an open script step, keeps an open owner step and question, and Enter then `y` resumes a stale run from the TUI (first real one: r-c4ba, `kill -9` in `verify`; Ctrl-C ending a run for good is deferred) |
| Mobile TUI, part 1 (no cycle; worked directly on `master`, 87f7ed5..e55545e) | `wf tui` used from a phone over SSH: the terminal's mouse reporting is on, so a tap works like a key and a swipe or the wheel scrolls; the bottom line is a bar of tappable buttons that wraps onto more rows on a narrow screen; a tap clears a notice or hides an error (it stays hidden until the error changes) |
| Mobile TUI, part 2 (no cycle; worked on a branch, 48dad0e..7f06829) | Under 60 columns each inbox and runs-list entry is a first line, a detail line and a gap; a tap selects an entry and a second tap opens it (on a wide screen too, where entries stay one row); a tap on an exit or workflow picks it on the answer and start forms |

## Next

In priority order. Sizes are guesses until each is pitched.

| # | Cycle | Adds | Size | Why |
|---|---|---|---|---|
| 1 | **Hardening and promotion: finish it** (`pitches/hardening-and-promotion.md`, in progress; done check 1 met) | Done check 2: a real cycle run with the pre-check, where at least one review is decided by the script and one is handed to the reviewer, both shown in the TUI with who decided | S | Nearly done, and the run adds the recorded results later promotions replay |
| 2 | **Decoupling (MVP)** (`pitches/decoupling.md`, in progress; two parts, each its own cycle. Part 1 built on branch `decoupling-core`, `cycles/decoupling-core/`; Part 2 onboarded on branch `decoupling-onboard`, `cycles/decoupling-onboard/`; the real-run done checks of both are the owner's) | Part 1, core: wf installed once and run from any repository; a project's workflow found in its repository or an external workflows repository; state outside the repository, a root per project; the base branch and the workflow's own directory given to the workflow; named run inputs, and a worktree base the workflow can work out per run from them (recorded); trust over every Ruby file a workflow loads; one inbox across projects; one agent CLI besides `claude`; and `wf skill`, an onboarding skill that has a coding agent design a project's workflow with the owner. Part 2: a Qt app and a client Rails repository onboarded with the skill, each delivering real work through its own workflow and scripts (smoke test, setup script, PR delivery, and a follow-up run that brings a PR's review feedback back through wf and pushes onto the same PR), with core growing only where a workflow proves it must. Done when this repository, a mature client Rails repository and a new Qt app in `~/Work` have each delivered real work (see MVP above) | L | The MVP's end state. Every later cycle is then shaped by several real projects, not by dogfooding alone |
| 3 | **Signed runner events** | A runner key per node signs runner events, verified like owner events. Each event carries the hash of the one before it, so a log shows tampering and gaps. Signers sign a request (run, payload, the last event they saw) that the runner orders and countersigns, instead of the stored event with its `seq`. Possibly trust for the scripts a workflow runs (brief §16) | M | Closes LEAKS §17: today anyone who can write the log can move a run. Proof of who decided depends on it, and it is the first piece of peer to peer: a peer must check a log it did not write |
| 4 | **Principals** | A roster of who can sign: people with several devices each, agent hosts, and runner nodes, with roles and revocation. A second human role (LEAKS §18), and steps that name which role must decide | M | "The right entity made the call" needs more than one entity. Every peer-to-peer stage needs it too |
| 5 | **The work-item ledger** | A cycle and a standalone iteration become wf's own signed records, logged like runs: created, graded, scope boundary, iterations planned and replanned, canceled with a reason, shipped. A run belongs to the item it builds. `wf run cycle` and `bin/cycle` read the ledger instead of `Status:` lines. The grade (nit, 1-day, 3-day) and unit template come over from personas as data, not as its shell scripts | L | The front half of the workflow (ingest, refine, cancel, measure) has nothing to build on until work is a record. Designed as the same kind of log as a run, so it syncs the same way later |
| 6 | **Shaping into the ledger** | Pitch, stress-test and slice (today the `draft-pitch`, `stress-test-pitch` and `draft-slices` skills) write ledger records as workflow steps the owner signs off. An iteration can be a question: its result is an answer, not shipped code, and the cycle is replanned from it as a recorded step. Cycle cancellation at any checkpoint | M | Iterations and cycles as the owner defined them, with their lifecycle recorded instead of hand-edited |
| 7 | **Plugins from real workflows** | Blocks drawn from what at least three real workflows share (the list Part 2 of decoupling starts, plus whatever the projects onboarded since have repeated): for example PR delivery, a build-and-launch smoke test, a setup script, the review pre-check. A workflow uses a block in a line and can still write its own. The onboarding skill learns to reach for blocks before writing from scratch. Each block is as small and plain-Ruby as the workflows it came from | M | Building workflows from smarter blocks, decided by what real projects repeat, not designed in advance. It comes after the ledger, so the blocks are built on the records they'll use |
| 8 | **Intake** | Sources are workflow scripts that propose ledger items: bugs logged, dependency and CVE scanners, maintenance needs, agents' followups, planned cycles. A triage step decides take, later or drop, signed by the owner. Automated triage only after the recorded decisions show what a script can safely decide (`wf agree` over triage) | L | The first goal, with structure first and automation second |
| 9 | **Shipping past the merge** | In workflows and their scripts, not core: a QA step beside review (agent or person, by role), deploy and health check after delivery (personas' `persona-deliver` has one), and a feature-flag convention an iteration can declare and the reviewer checks | M | An iteration is "safe to ship" partly because it is flagged; delivery today ends at master |
| 10 | **Bounding what agents do** | Mostly in workflows: per-step limits on an agent's actions (paths, tools, network), checked by a script after the turn, not only by the reviewer. More promotions through `wf agree` as recorded runs pile up | M | Exits bound what an agent concludes; nothing yet bounds what it does in its worktree |
| 11 | **Risk and maturity policy** | In workflows, not core: plain Ruby in `workflow.rb` that reads risk signals (paths touched, a security tag, grade, outcome history) to pick the gates and which role signs off, instead of `fix` or `gated` by hand. Outcome records on shipped items (as personas' `outcomes` persona does), so the owner can see when to tighten or loosen | M | How the workflow evolves from move-fast mode to high stakes, as data the Ruby reads, not as a new DSL |
| 12 | **Peer to peer** (iroh, through a small Rust sidecar wf talks to locally) | In stages, each useful alone: (a) read-only copies, so a phone follows runs and the ledger; (b) remote answers, where the owner signs from any device and the runner orders them; (c) remote agent hosts that run their own adapter and report over the network; (d) several people in their own roles. Liveness becomes a lease the runner signs instead of a `flock`. Git still carries the code | L+ | Agents and people connect from their own devices. Cycles 3 to 5 are its groundwork, so this one is transport, not a redesign |

## Known bugs

Found while dogfooding; not scheduled. Each says what is wrong and what is undecided.

### An interrupted run cannot be cleaned (found 2026-11-28, run r-832c)

- **Symptom:** after a Ctrl-C the runner appends `run.ended{cause: "error", reason: "interrupted", rc: 130}`, and the fold gives state `error`. `wf clean --force r-832c` then says `left alone: stale (no run.ended and no runner holds it); --force cleans only an ended run`, though the log has a `run.ended`. `wf dismiss` refuses it too, since it is not `blocked`. The owner has to remove the worktree, branch and tab by hand.
- **Cause:** `Clean::ENDED` (`lib/wf/clean.rb:13`) is `done blocked interrupted`, so `error` fails the check, and the message blames a missing `run.ended` that is there. Whether the Ctrl-C case should fold to `interrupted` rather than `error` is unchecked.
- **Solution undecided.** The options so far:
  - Count `error` as ended in `Clean::ENDED`, and fix the message to say what the state is.
  - Fold an interrupted `run.ended` to `interrupted`, the state clean already accepts.
  - Do not treat `error` as terminal. Let the owner try to revive an errored run (as `wf resume` does for a stale one), and clean only what the owner abandons. This is the direction the owner leans toward, and it changes what `error` means in the projection, `wf inbox` and the TUI, so it needs a pitch rather than a patch.
- **Workaround:** `git worktree remove --force .wf/worktrees/<run>`, `git branch -D wf/<run>`, close the herdr tab.
