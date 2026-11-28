---
status: in progress
pitched: 2026-11-28
started: 2026-11-28
completed: ~
audited: ~
slices: ~
---

# Decoupling: wf on projects that aren't wf

Roadmap cycle 2, and the MVP's end state. The same installed wf delivers real work on this repository, on a mature client Rails repository and on a new Qt app in `~/Work`, without editing wf's own code for any of them.

wf's core stays small. What differs between projects (how they verify, how they ship, how a worktree is set up, which agents run) lives in each project's workflow and its scripts, not in wf. Reusable blocks come later, as plugins drawn from what the real workflows written here turn out to share. The overlap between them is the evidence for those plugins, so it is expected.

## Problem

wf has delivered dozens of runs, all on itself. The owner can't point it at anything else.

**It only runs from this checkout.** There is no `wf` on the owner's `PATH`. To use it on a kid's Qt app, the owner would have to run this repository's executable with this repository's Ruby, from inside another project that has no Ruby at all or, in a client's Rails app, pins a different one.

**It only looks for a workflow in the project's own repository.** Clients haven't adopted wf, so their workflows can't go in their repositories. They have to live somewhere the owner controls, and wf can't find them there.

**wf writes into the project.** Run state goes in a `.wf/` directory in the checkout. That's fine for the owner's projects. It is not acceptable in a client's repository, where nothing from wf should land.

**Writing a workflow for a new project starts from a blank page.** The only real workflow is this repository's, and it's full of this repository's specifics: `master`, `bin/deliver`, `bin/test`, the gate on its own files. Writing one for a Qt app with no tests, or for a Rails app that ships through PRs behind slow CI and whose worktrees need gems, credentials and a database, means knowing wf's workflow language and contracts well. Today only the owner does. That's the adoption barrier for every new project, and there are many new projects: the owner and the owner's kids start one most weeks.

**Trust doesn't cover enough.** Trust is the digest of `workflow.rb` alone. Once several client workflows share Ruby helpers kept beside them, a trusted workflow can load a file nobody reviewed.

**A run can only start fresh.** Every run branches from the base its workflow fixed when it was written. Pull requests on client projects collect review feedback, and that work has to land on the PR's own branch. Today it can't come back through wf at all, so it would be done by hand, outside the record.

**It has only been tried with one agent vendor.** Every agent is `claude`. The personas project shows the value of a builder and a reviewer from different model families, but no other CLI has been tried with wf.

## Appetite

Two cycles, bet on separately. Part 1 is the core changes. Part 2 onboards the three target projects using the onboarding skill, and adds to core only what a real workflow proves it needs. The owner can stop after Part 1 and keep what shipped. Signing, other people's keys, the work-item ledger, plugins and syncing between machines are out of scope; each has its own roadmap cycle.

## Solution

### Part 1: core

**Installed once.** wf installs as a tool on the owner's `PATH`, with its own Ruby, so it works the same in a project with no Ruby and in one that pins another version. `wf --version` says which version is running.

**A project's workflow is found in one of two places.**
- *In the repository*, as today. This is where the owner's and the kids' projects keep theirs, and it is the best case for adoption.
- *In an external workflows repository* the owner keeps under version control, with one directory per project holding that project's workflow and the scripts it runs. The owner names these repositories once, in a user-level config:

```toml
# ~/.config/wf/config.toml
workflow_repos = ["~/dev/kjlape/client-workflows"]
```

A project is matched by its origin remote's owner and name, or by its directory name when it has no remote. When both places have a workflow, the repository's own wins: that's the upgrade path for a client who later adopts wf. A project with neither gets a refusal that names both places wf looked and points at `wf skill`.

**`wf where` says what wf will use here:**

```
$ cd ~/clients/acme/storefront
$ wf where
project   acme/storefront           (from origin, git@github.com:acme/storefront.git)
workflow  ~/dev/kjlape/client-workflows/acme/storefront/workflow.rb   (external, trusted)
state     ~/.local/state/wf/acme/storefront
base      main                      (origin's default branch)
```

```
$ cd ~/Work/lush
$ wf where
project   lush                      (no remote: named after its directory)
workflow  ./workflow.rb             (in the repository, not trusted: wf trust 9c1f…)
state     ~/.local/state/wf/lush
base      master                    (the checked-out branch; no remote)
```

**State lives outside the repository**, under the user's state directory, with one root per project. Two projects never share a root, so one client's prompts, logs and agent output never sit beside another's. `WF_STATE_DIR` still overrides it. A repository that already has a `.wf/` (this one) keeps using it, and `wf where` says so.

**The workflow learns its project.** A workflow can read the base branch, the main checkout and where its own directory is, so its prompts and scripts name the real branch and find their own files. wf never assumes `master`.

**Named run inputs, and a worktree base chosen per run.** A run can be started with named inputs beside its request, from the CLI or from the TUI's start form:

```
$ wf run pr-feedback --input pr=123 "address the review on #123"
wf: run r-7a2e  base origin/acme-checkout-fix at 5d91c0e  (from input pr=123)
```

The workflow reads its inputs as it reads its request. Its worktree base can be fixed, as today, or worked out per run from the inputs, for example by a script that fetches a pull request's branch and names its head. Core records the inputs and the commit the base resolved to, so the run view shows where a run started and a resumed run starts from the same place. Core knows nothing about pull requests: `pr=123` means something only to the workflow that reads it.

**Trust covers what the workflow loads.** A workflow's digest covers the workflow file and every Ruby file it loads, wherever it lives. A change to any of them makes the workflow untrusted again until the owner reviews it with `t` in the TUI, which shows every file the digest covers. Scripts are pinned at run start, as today.

**One inbox across projects.** With state split per project, the owner still needs one place to see what's waiting on them. `wf inbox` and the TUI list waiting runs from every project on this machine, each labeled with its project. Each project's data stays in its own root; only the owner's screen brings them together.

**Agent CLIs other than `claude`.** A workflow names each agent's launch command, as it does now. wf can tell when at least one other CLI (codex or pi) is idle, and that agent can post its results. An agent wf can't work with fails as soon as its first turn starts, naming the agent, instead of hanging the run.

**`wf skill`: an onboarding skill for coding agents.** wf ships a skill, a document written for coding agents, that teaches an agent to design a workflow for a project with the owner. It's kept with wf, so it always matches the installed version's workflow language and contracts.

```
$ wf skill                 # print it, for any agent to read
$ wf skill install         # put it where Claude Code finds skills
installed wf-onboard (wf 0.9.0) to ~/.claude/skills/wf-onboard
```

The skill has the agent:
- read the project: its language and build, its tests, its default branch and remote, how it ships today, and what setting up a fresh checkout takes;
- ask the owner what it can't read: where the workflow should live (checked into the project, or kept in an external workflows repository), how work ships (fast-forward the base branch or open a PR), which agents build and review, what the owner must approve, and what counts as verified;
- write the workflow and its scripts in that place, starting from patterns it can read in existing workflows (this repository's, and those in the owner's workflows repositories), and copying what fits rather than depending on it;
- check its work: `wf where` resolves to the new workflow, the workflow loads, and each script runs on its own (the Qt build and smoke test, the setup script, the delivery script dry-run);
- hand off to the owner to review and trust, and suggest a first small request to try.

Everything project-specific stays in what the skill writes. The skill is text, so improving it doesn't add code to core.

### Part 2: three real projects, onboarded with the skill

The owner onboards each target project by asking an agent to use the skill, then sends one real request through the workflow it wrote. Each workflow and its scripts live in that project's chosen place.

- **A new Qt app in `~/Work`**, its workflow in its own repository. Verify builds from clean, then launches the binary offscreen and checks it stays up without crashing until it's closed. Delivery fast-forwards the base branch. The reviewer is an agent other than `claude`.
- **A mature client Rails repository**, its workflow in the external workflows repository. The workflow's first step is a setup script that installs gems, links credentials and prepares a database for the worktree. Local verify runs a focused subset of the suite. Delivery pushes the branch and opens a PR whose description says what wf did (the run, each review's verdict and who decided it, what verify ran). It counts as delivered when the PR's checks pass, and failing checks go back to build. wf's review decides whether to open the PR. The client's own reviewers and rules decide the merge.
- **Review feedback on that client's pull requests comes back through wf.** The owner starts a follow-up run by hand, naming the PR, from the CLI or the TUI. It works for any PR on the project, including ones people opened. The project's follow-up workflow fetches the PR's review comments into the build's prompt, builds on a fresh branch from the PR's head, reviews and verifies as usual, and pushes onto the PR's branch, so the PR updates in place and its checks run again. The run changes code only. The owner replies to reviewers and resolves threads.
- **This repository**, from the installed wf, with its own workflow unchanged.

**Core grows only when a workflow proves it must.** When one of these workflows can't do something in Ruby and scripts, the cycle adds the smallest core change that unblocks it, and DECISIONS records which workflow needed it and why. Cleaning up a worktree (`wf clean` runs outside any run, so a workflow can't do it) is the likeliest case. Whatever the skill and the three workflows show they share goes into a list for the plugins cycle, not into core.

### Done when

1. **Part 1:** the installed wf runs this repository's `fix` from outside this checkout. `wf where` resolves a client repository (external workflow) and a Qt app (in-repo workflow) correctly. The inbox shows waiting runs from two projects. A changed helper file makes a workflow untrusted. A run started with an input builds on a base its workflow worked out from that input, and the run view shows the input and the base commit. A non-`claude` agent completes a turn. `wf skill` prints the skill and `wf skill install` installs it.
2. **Part 2:** a new Qt app in `~/Work` and a mature client Rails repository, each onboarded by an agent using the skill, each deliver a real change: by fast-forward with a non-`claude` reviewer, and by a PR with passing CI and nothing from wf committed to the client's repository. A follow-up run on that PR addresses real review feedback and pushes onto the same PR, whose checks pass again. This repository's runs work unchanged from the installed wf. DECISIONS lists every core change Part 2 needed and the workflow that needed it, and the cycle leaves a list of what the workflows share.

## Rabbit Holes

- **Shipping workflows in core.** The general `fix`, `gated` and `cycle`, delivery modes and project-type detection are tempting to build in. That decides the blocks before any real workflow has shown which ones recur. Keep them in the projects' workflows and the skill's guidance. Plugins come after.
- **`wf init` with project detection.** Detecting qmake, CMake or Rails and generating a workflow is project knowledge in core. The skill does that job with an agent, and wf only prints a document.
- **A skill that writes the whole workflow unattended.** Where the workflow lives, how it ships and what the owner approves are the owner's decisions. The skill asks for them; it doesn't guess them.
- **A package system for external workflows.** Versions, a registry, workflows installed as gems. A git repository the owner keeps is enough for a handful of clients, and its history is the versioning.
- **Watching PRs.** Polling open PRs and starting a follow-up whenever a comment lands is tempting once follow-ups work. It means deciding which comments are work and which are conversation, and that's the owner's call for now. Automatic triggers come with intake (roadmap 8). In the MVP the owner starts each follow-up.
- **PR knowledge in core.** A `--pr` flag, or wf fetching comments itself, would make core a GitHub client. Named inputs and a base computed per run are all core offers. The follow-up workflow's scripts do the rest.
- **Reusing the original run's branch or worktree.** Checking the PR's branch out directly collides with a worktree that may still have it checked out, and ties the follow-up to the first run's leftovers. Build on a fresh branch from the PR's head, and push onto the PR's branch at delivery.
- **Orchestrating services.** If a client app needs Redis or Elasticsearch, its setup script starts them or points at shared ones. Don't build service management into wf.
- **A full agent abstraction.** Each vendor's CLI differs in how it shows it's idle and how it runs a command. Prove one non-`claude` agent end to end. Check first, before Part 1 commits to it, that herdr can tell when that agent is idle. Generalizing beyond what one second agent needs is speculation.
- **Moving planning out of repositories now.** Client planning needs a home outside the client's repository, and for the MVP that's the project's directory in the external workflows repository. A real store for work items is the ledger cycle (roadmap 5).
- **Smart test selection.** Working out which tests a change affects in a big Rails app is a project in itself. The focused subset is the project's own command, and CI is the backstop.

## No Gos

- Doesn't ship general workflows, delivery modes or project templates with wf.
- Doesn't detect project types or generate workflows itself; only the skill, run by an agent, writes them.
- Doesn't merge a client's pull request, reply to the client's reviewers, or resolve their threads.
- Doesn't watch pull requests or start follow-up runs on its own.
- Doesn't give the kids or anyone else their own keys; the owner answers and approves every run.
- Doesn't send any run data off the machine, or sync between machines.
- Doesn't run agents in containers or limit what they do in their worktree.
- Doesn't work outside a git repository.
- Doesn't change the event log, its signatures or how runs are recorded.
- Doesn't publish wf for people other than the owner to install.
- Doesn't move this repository's existing `.wf/` state or change its workflow.
