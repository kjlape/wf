---
status: pitched
pitched: 2026-11-28
started: ~
completed: ~
audited: ~
slices: ~
---

# Decoupling: wf on projects that aren't wf

Roadmap cycle 2, and the MVP's end state. The same installed wf delivers real work on this repository, on a mature client Rails repository and on a new Qt app in `~/Work`, without editing wf's own code for any of them.

## Problem

wf has delivered dozens of runs, all on itself. The owner can't point it at anything else.

**It only runs from this checkout.** There is no `wf` on the owner's `PATH`. To use it on a kid's Qt app, the owner would have to run this repository's executable with this repository's Ruby, from inside another project that has no Ruby at all or, in a client's Rails app, pins a different one.

**The workflows are this repository's.** `fix`, `gated` and `cycle`, the delivery gate, the round cap and every prompt live in one `workflow.rb`, and the scripts it calls are this repository's `bin/`. They fast-forward `master`, run this repository's tests, and treat this repository's `workflow.rb` and `bin/` as the gate. A new project would copy all of it and edit it by hand, and the copies would drift.

**wf writes into the project.** Run state goes in a `.wf/` directory in the checkout, and the cycle workflow reads planning files committed beside the code. That's fine for the owner's own projects. It is not acceptable in a client's repository: the clients haven't adopted wf, and nothing from it should land in their code.

**It assumes this repository's way of shipping.** Delivery means fast-forwarding a local `master` once one test command passes. A client's Rails app ships through a pull request on `main`, behind a CI suite too slow to run on every round, and behind the client's own reviewers. A fresh worktree of it won't even boot without gems, credentials and a database. A kid's Qt app has no tests at all, so passing tests proves nothing there.

**It assumes one agent vendor.** Every agent is `claude`. The personas project already shows the value of a builder and reviewer from different model families, and nothing here has tried another CLI.

## Appetite

Three cycles, one per part below, each bet on separately and each ending with a real delivery on one of the target projects. After any of them the owner can stop and keep what shipped. The scope is finding, running and delivering on other projects. Signing, new people's keys, the work-item ledger and syncing between machines are out of scope; they have their own roadmap cycles.

## Solution

### Part 1: wf anywhere

**Installed once.** wf installs as a tool on the owner's `PATH`, with its own Ruby, so it works the same in a project with no Ruby and in one that pins another version. Upgrading wf is one command, and `wf --version` says which version is running.

**`wf where` says what wf will use here.** Every command resolves the same four things, and `wf where` prints them:

```
$ cd ~/clients/acme/storefront
$ wf where
project   acme/storefront           (from origin, git@github.com:acme/storefront.git)
workflow  ~/dev/kjlape/client-workflows/acme/storefront/workflow.rb   (shared, trusted)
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

**A project's workflow is found in one of two places.**
- *In the repository*, as today. This is how the owner's and the kids' projects work, and it is the best case for adoption.
- *In a shared workflows repository* the owner keeps under version control, holding a directory per client project, with that project's workflow and the scripts it runs. The owner names these repositories once, in a user-level config:

```toml
# ~/.config/wf/config.toml
workflow_repos = ["~/dev/kjlape/client-workflows"]
```

When both exist, the repository's own wins, and `wf where` says the shared one was passed over. That's the upgrade path for a client who adopts wf: they commit a workflow, and it takes over. A project with neither gets a refusal that names both places it looked and suggests `wf init`.

**Trust works the same wherever the workflow lives.** A workflow is refused until its digest is trusted, whether it's in the repository or the shared one, and `t` in the TUI reviews either.

**State lives outside the repository**, under the user's state directory, one root per project. Two projects never share a root, so one client's prompts, logs and agent output never sit beside another's. `WF_STATE_DIR` still overrides it. A repository that already has a `.wf/` (this one) keeps using it, and `wf where` says so; moving it is the owner's call.

**The base branch is read, never assumed.** It is the remote's default branch, or the checked-out branch when there's no remote. Prompts, reviews and delivery all name the real branch.

**One inbox across projects.** With state split per project, the owner still needs one place to see what's waiting on them. `wf inbox` and the TUI list waiting runs from every project on this machine, each labeled with its project. Opening one works as it does today. Each project's data stays in its own root; only the owner's screen brings them together.

A project must be a git repository. In a directory that isn't one, wf refuses and says to `git init`.

### Part 2: workflows that come with wf

**wf ships `fix`, `gated` and `cycle`, and the scripts they run.** A project's workflow file uses them and sets only what is particular to it: its agents, its verify command, how it delivers, and which of its files are the gate. This repository's `workflow.rb` becomes one more user of the shipped workflows, and its runs behave as they do today.

**`wf init` writes a starter workflow**, into the repository, or into the shared repository with `--shared`. It guesses the verify command from what it finds and says what it guessed:

```
$ cd ~/Work/fray
$ wf init
found     fray.pro (qmake)
verify    build with qmake and make, then launch it offscreen as a smoke test
agents    dev: claude --model sonnet   reviewer: codex
delivery  fast-forward master
wrote     ./workflow.rb   (review it, then: wf trust 4be0…)
```

**Verify is whatever the project names.** A Rails app names its test command, or a focused subset (Part 3). A Qt app with no tests gets the build-and-launch smoke test: it builds from clean, then the binary starts offscreen and stays up without crashing until wf closes it. A failure sends the build back with the build or crash output, as a failed test run does today.

**Delivery is chosen per project.**
- *Fast-forward* the base branch in the main checkout, as today: this repository and the kids' apps. "Behind" goes back to build for a rebase, as today.
- *Pull request:* wf pushes the run's branch and opens a PR against the base. The PR's description says what wf did: the run, each review's verdict and who decided it, and what verify ran. The iteration counts as delivered when the PR is open and its checks pass. Failing checks go back to build as a round. A conflict with the base goes back as "behind" does.

**The gate follows the workflow.** In a project whose workflow lives in the repository, a change to the workflow or its scripts still waits for the owner's signed merge, as it does here. A project whose workflow lives in the shared repository has nothing on its branch that could change its own workflow, so it has no gate step.

**Agents are any CLI, set per project.** A workflow names each agent's launch command, as now. The MVP proves it with at least one agent other than `claude` (codex or pi), so a project can have a builder and a reviewer from different vendors. An agent that can't take part (wf can't tell when it is idle, or it never posts a result) fails loudly when the run starts, naming the agent, instead of hanging the run.

### Part 3: client Rails repositories

**Setup and teardown hooks per project.** A workflow can name a setup script that runs in each fresh worktree before the first step, and a teardown script that `wf clean` runs. For a Rails app, setup installs gems, links credentials and prepares a database for that worktree. A failed setup ends the run blocked, with the hook's output, before any agent starts. For a shared workflow the hooks live in the shared repository, so the client's repository doesn't change.

**Slow suites: verify locally on a focus, and treat CI as the whole suite.** The project's local verify can be a focused subset, such as the tests that touch the changed files. In pull-request delivery the PR's CI checks are the full verify: red sends it back to build, green delivers.

**The client's review rules decide the merge.** wf's review is a check before people see the change: it decides whether to open the PR, not whether to merge it. The client's required approvals, CODEOWNERS and conventions gate the merge, and wf never merges a client's PR.

**Client data stays on the machine and in its own place.** Each client's state root holds everything wf records for that client. wf sends none of it anywhere, and nothing from one client's runs appears in another's prompts.

### Done when

1. **Part 1:** the installed wf (not this checkout) runs this repository's `fix` with its state outside the repository, and `wf where` resolves a client Rails repository (shared workflow) and a Qt app in `~/Work` (in-repo workflow) correctly. The cross-project inbox shows waiting runs from two projects.
2. **Part 2:** a new Qt app in `~/Work` gets a real change delivered by fast-forward through a shipped workflow written by `wf init`, verified by the smoke test, and reviewed by an agent other than `claude`. This repository's runs work unchanged on the shipped workflows.
3. **Part 3:** a mature client Rails repository gets a real change delivered as a PR with passing CI, from a workflow in the shared repository, with a setup hook that boots the worktree, and with nothing from wf committed to the client's repository.

## Rabbit Holes

- **No workflow file at all.** It's tempting to have wf detect the project and run with no file. But trust works on the digest of a file the owner has read, and an inferred workflow can't be trusted that way. `wf init` writing a file to review is the zero-config path.
- **A package system for shared workflows.** Versions, a registry, workflows installed as gems. A git repository the owner keeps is enough for a handful of clients. If workflows need versioning, that's what the repository's history is.
- **Following a PR to its merge.** Answering client reviewers' comments, rebasing after their approvals, waiting days to merge. That's a different loop with people outside wf. Delivery ends when the PR is open and green. Following PRs gets its own pitch if the MVP shows it's needed.
- **Orchestrating services.** The setup hook is the project's script. If a client app needs Redis or Elasticsearch, the hook starts them or points at shared ones. Don't build service management into wf; personas' and the dotfiles worktree hooks show the hook is enough.
- **Matching projects by path.** Checkouts move and get cloned twice. Match by the origin remote's org and name, and fall back to the directory name only when there's no remote. If two remotes collide, add an explicit override then, not now.
- **A full agent abstraction.** Each vendor's CLI differs in how it shows it's idle and how it runs a command. Prove one non-`claude` agent end to end through the existing launch command, and check first, before Part 2 commits to it, that herdr can tell when it's idle. Generalizing beyond what one second agent needs is speculation.
- **Moving planning out of repositories now.** Client planning needs a home outside the client's repository, and for the MVP that's the client's directory in the shared repository, where the cycle workflow reads it. A real store for work items is the ledger cycle (roadmap 5); don't build it here.
- **Smart test selection.** Working out which tests a change affects in a big Rails app is a project in itself. The focused subset is the project's own command, and CI is the backstop.

## No Gos

- Doesn't merge a client's pull request, or reply to the client's reviewers.
- Doesn't give the kids or anyone else their own keys; the owner answers and approves every run.
- Doesn't send any run data off the machine, or sync between machines.
- Doesn't run agents in containers or limit what they do in their worktree.
- Doesn't work outside a git repository.
- Doesn't change the event log, its signatures or how runs are recorded.
- Doesn't publish wf for people other than the owner to install.
- Doesn't move this repository's existing `.wf/` state.
