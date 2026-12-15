---
name: wf-onboard
description: Design a wf workflow for a project with its owner, then write it and its scripts and check them. Use when asked to onboard a project to wf, set wf up here, write a workflow.rb, or when wf refuses with "no workflow for <project>".
---

# Onboard a project to wf

This skill came with wf {{version}}. It matches that version's workflow language and contracts. If `wf --version` says otherwise, run `wf skill install` again.

wf runs a workflow: a Ruby file the owner trusts, which asks coding agents, scripts and the owner to do steps, records everything in an append-only log, and moves on when each one reports. wf ships no general workflows. Every project gets its own, written for how that project builds, verifies and ships. You are going to write one with the owner.

Work in this order: read the project, ask the owner what you can't read, write the workflow and its scripts, check them, hand off. Don't guess the owner's decisions. Where the workflow lives, how work ships, who reviews and what the owner approves are theirs to make.

## 1. Read the project

Find out, and note what you found:
- `wf where`: the project's name (origin's `owner/name`, or the directory's name), where wf looked for a workflow, its state root and its base branch. Run it first.
- The language, build and run commands: `Gemfile`, `package.json`, `*.pro` (qmake), `CMakeLists.txt`, `Makefile`, `mise.toml`, `.tool-versions`, the README.
- The tests: how to run all of them, how to run a focused subset, and how long the full suite takes. In a large Rails app, a full local run may be too slow for every round.
- The default branch and the remote: `git remote -v`, `git symbolic-ref refs/remotes/origin/HEAD`. No remote means no PRs.
- How work ships today: straight to the default branch, or PRs with CI (`.github/workflows/`), CODEOWNERS, required reviews.
- What a fresh checkout needs before tests run: gems or packages, credentials (`config/master.key`, `.env`), a database, services. A run works in a fresh git worktree, so the workflow's first step has to do that setup.
- Existing workflows to learn from: wf's own repository has a `workflow.rb`. Each repository in `workflow_repos` (in `~/.config/wf/config.toml`) has one directory per project. Copy what fits. Never `require_relative` across projects.

## 2. Ask the owner

Ask only what you couldn't read, in one batch:
1. **Where should the workflow live?** Either checked into this repository (`./workflow.rb` beside its scripts), or in an external workflows repository the owner keeps, for projects that shouldn't hold wf files (a client's). External means `<workflow_repo>/<owner>/<name>/workflow.rb` (or `<workflow_repo>/<name>/` with no remote), with that repository listed in `~/.config/wf/config.toml`:
   ```toml
   workflow_repos = ["~/dev/client-workflows"]
   ```
   If both places have one, the repository's own wins.
2. **How does work ship?** Fast-forward the base branch in the main checkout, or push a branch and open a PR that waits on CI?
3. **Which agents build and review?** Each is a CLI command (`claude --model sonnet`, `codex`, `pi`). A builder and a reviewer from different vendors catch different things. On herdr, wf tells when an agent's turn ends by asking herdr whether the agent is idle, so the CLI must be one herdr sees (`herdr integration status`).
4. **Which multiplexer do the agents run in?** herdr (the default) or tmux; check which one the owner works in (`$TMUX` is set inside tmux). Each agent gets a herdr tab, or a window in the run's own tmux session. On tmux:
   - wf sees no agent status, so a turn ends when the agent posts its result or at the turn timeout (30 minutes by default). Recommend `limits turn_timeout:` (in the workflow block) set to what a turn should take, and ask the owner for the number.
   - Nothing comes back after a reboot: a resumed run reopens its agent with the log so far.
   - Ask whether runs go on the owner's default tmux server (`mux :tmux`) or a separate one (`mux :tmux, socket: "agents"`, the server `tmux -L agents` reaches).
   - For Claude Code, tell the owner to trust the state root once (`wf where` shows it; start `claude` there and accept the dialog), or the project for a workflow without `worktree`. Otherwise its first-run trust dialog, whose default is "No, exit", takes wf's first prompt and Enter and the agent quits.
5. **What must the owner approve?** Every delivery, only some (a gate on certain paths), or none.
6. **What counts as verified?** The test command, a focused subset, a build plus a launch smoke test for an app with no tests, or the PR's CI.

## 3. Write the workflow

A workflow file declares its collaborators at the top, then one or more `workflow :name do ... end` blocks. The block is plain Ruby, run when the run starts. Loops, branches and helpers are ordinary Ruby. There is no edge table.

```ruby
worktree base: project.base          # each run in its own git worktree, from the base branch
mux :tmux                            # only on tmux; herdr is the default
agent  :dev,      launch: "claude --model sonnet"
agent  :reviewer, launch: "codex"
script :setup,    run: File.join(project.dir, "bin/setup")    # in the workflow's own directory
script :tests,    run: "bin/test"                             # relative: in the run's worktree
script :deliver,  run: File.join(project.dir, "bin/deliver")
human  :owner

workflow :fix do
  limits turn_timeout: 20.minutes     # on tmux, how long a turn may take
  step :setup, by: :setup
  loop do
    halt "#{entries(:build)} rounds without delivery; over to the owner" if entries(:build) >= 3
    build  = step :build,  by: :dev, prompt: "Implement the request. Commit on the run's branch."
    review = step :review, by: :reviewer, prompt: "Review `git diff #{project.base}...HEAD`.",
                           exits: [:approve, :changes], shows: [build]
    next if review.exit == :changes
    tests = step :verify, by: :tests, exits: [:done, :failed]
    next if tests.exit == :failed
    shipped = step :deliver, by: :deliver, exits: [:done, :escalate, :failed]
    break if shipped.exit == :done
    halt "deliver #{shipped.exit}: #{shipped.text.strip}"
  end
end
```

### The language

- `workflow :name, description: "<one plain sentence>", inputs: [...] do ... end`. Always give each workflow a `description:`: one sentence saying what it does for the owner ("Update a dependency from a PR"). It is optional, but `wf where`, `wf run` (with no workflow or an unknown one) and `wf skill run` list it, so the owner and later agents can tell the workflows apart.
- `agent :name, launch: "<command>"` (optional `cwd:`). `launch:` and `cwd:` may be callables taking a launch context (`ctx.run`, `ctx.role`, `ctx.step`, `ctx.worktree`, `ctx.repo_root`, `ctx.project`, `ctx.inputs`). Each role gets one terminal tab per run, reused by its later steps.
- `script :name, run: "<command>"` runs `/bin/sh -c <command>` in the worktree, JSON on stdin. `fallback: :agent` makes it a pre-check that decides what it is sure of and hands the rest to that agent (see Scripts below).
- `cleanup :name` names a declared script (no `fallback:`) that wf runs once the run is over, however it ended: done, `halt`, blocked, an error or Ctrl-C, after the last step. `wf clean` runs it for a run whose runner never did. **Declare one whenever the workflow sets up anything that outlives a process** (a compose cluster, a database, a background server). It must be safe to run again, and safe when there is nothing to tear down. Its stdin is a script's JSON plus `ending` (`cause`, `reason`, `message`). A failure doesn't change how the run ended, but `wf clean` then keeps the worktree.
- `human :owner`: the owner answers `by: :owner` steps, from `wf tui` or `wf answer <exit> "<text>"`, signed with their key. With an owner bound, agents can also `wf ask` mid-step.
- `mux :herdr` (the default, no line needed) or `mux :tmux`, optionally `mux :tmux, socket: "<name>"` for the server `tmux -L <name>` reaches. Once at the top level. Each run records it, so changing it later doesn't move runs already started.
- `worktree`: each run gets its own worktree on branch `wf/<run>`. `worktree base: "<ref>"` sets where it starts (default `HEAD` of the main checkout). `worktree base: ->(run) { ... }` works it out per run from `run.inputs` and `run.project`, called once at the start. It returns a ref, and the commit it resolves to is recorded.
- `step :name, by: :who, prompt: "...", exits: [...]` asks a collaborator and returns a `Result` (`.step`, `.exit`, `.text`). `exits:` lists the outcomes your Ruby handles (default `[:done]`). An agent may also report `blocked`, and any exit not listed ends the run blocked. A script's exits are `done` (exit 0), `escalate` (exit 2) and `failed` (anything else). Other options: `turn_timeout:`, `input:` (a hash given to a script), `shows:` (which earlier `Result`s this turn's prompt lists; `[]` for none).
- `halt "<why>"` ends the run blocked with that message. `entries(:step)` is how many times this run has entered the step, counted from the log, so loops can cap themselves. `limits turn_timeout:, no_result_retries:, start_timeout:, max_step_entries:` applies from where it is called.
- `project.name`, `project.base` (the base branch), `project.checkout` (the main checkout) and `project.dir` (the workflow's own directory), at the top level and in the block. Never write `master` or `main` into prompts or scripts. Use `project.base`, or `$WF_BASE_BRANCH` in scripts.
- `inputs[:name]`: the run's named inputs, from `wf run <workflow> --input name=value "<request>"` or the TUI's start form (lines `--input name=value` before the request). Values are strings. Only your workflow knows what they mean. Declare the ones a workflow needs, `workflow :feedback, inputs: [:pr] do`, and `wf run` starts no run without them while the TUI's start form asks for each in its own field; don't `halt` on a missing input in the workflow body.
- `wf_version "{{version}}"` at the top of `workflow.rb`: the wf it is written for. Always add it. After a wf upgrade, `wf migrate` reads it and prints the steps to bring the workflow up to date.
- Helpers: `require_relative "lib/ship"` at the top level, with a string literal naming a relative path (an absolute one is refused). wf reads each such file before evaluating anything, and the trust digest covers all of them. Constants and DSL calls in a helper belong to the workflow. Keep a helper beside the workflow that uses it. Don't share one across projects.

### Agents

An agent gets the request, the results its step shows, the step's prompt, and how to finish. It finishes with `wf done "<summary>"`, `wf blocked "<why>"`, or for another exit its step offers, `wf post step.reported exit=<exit> "<text>"`. With an owner bound, it can `wf ask "<question>"` without ending the step, offering 2 to 4 choices with `--option "<label>: <why>"` that the owner picks from or answers outside. Its environment has `WF_RUN`, `WF_ROLE`, `WF_STATE_DIR`, `WF_WORKTREE`, `WF_BASE` (the commit the run started from), `WF_PROJECT`, `WF_BASE_BRANCH`, `WF_CHECKOUT` and `WF_WORKFLOW_DIR`. On herdr, a turn ends when the agent posts and herdr reports it idle, and if herdr never sees the CLI as an agent, the run ends `agent_unseen` before the first turn, unless the workflow sets `limits turn_timeout:`. On tmux, a turn ends when the agent posts, exits, or reaches its turn timeout, and wf warns once when the workflow has not set `limits turn_timeout:`.

### Scripts

A script's stdin is JSON: `run`, `workflow`, `step`, `request`, `worktree`, `cwd`, `commit` and `base` (in a run with a worktree), `input` (the step's `input:`), and `inputs` (the run's named inputs, when there are any). Its stdout is the step's text. Exit 0 is `done`, 2 is `escalate`, anything else is `failed`. Its environment is the agent's, plus `WF_STEP` and without `WF_ROLE`. Files a `run:` string names by a relative path (`bin/test`), or by an absolute path under `project.dir`, are pinned at run start. If an agent changes one, the step is refused (`wf: not run: ... changed since the run started`) and reported as `escalate`. A callable `run:` is not pinned. Use one to run the main checkout's copy on purpose.

A `fallback:` script prints a JSON verdict to decide, `{"exit": "approve", "text": "docs only"}` with exit 0, or exits 2 to hand the step to the agent, with its stdout as the note. Check a pre-check against what the agent actually decided with `wf agree <step> <script>`.

### Patterns to copy (adapt, don't depend)

- **Fast-forward delivery** (personal projects): `bin/deliver` checks the branch is ahead of `$WF_BASE_BRANCH` and that the main checkout is clean and on it, then `git -C "$WF_CHECKOUT" merge --ff-only wf/$WF_RUN`. When the base has moved on, print `behind: ...` and exit 2, so the workflow sends dev back to rebase. wf's own `bin/deliver` is a worked example.
- **Build and launch smoke test** (a Qt app with no tests): build from clean (`qmake6 && make -j` or `cmake -B build && cmake --build build`), then start the binary with `QT_QPA_PLATFORM=offscreen` and check it is still running after a few seconds. Exit 0 if it stayed up, 1 with the output if it crashed or exited. An app that needs a GPU to present (SDL_GPU, Vulkan) can't run offscreen: start it under a headless compositor instead (`WLR_BACKENDS=headless sway` with its own `XDG_RUNTIME_DIR`, a short path under `/tmp`, since a Wayland socket's path must fit in 108 bytes), so no window opens on the owner's screen.
- **Setup script** (a Rails app): the first step. `bundle install`, link `config/master.key` and `.env` from `$WF_CHECKOUT`, `bin/rails db:prepare` against a database named for the run, and start or point at any services it needs. Keep it idempotent, so a resumed run can run it again. Whatever it starts (a compose cluster, a database), a teardown script stops, declared as the workflow's `cleanup`, so no path out of a run leaves it up. Build images keyed by what goes into them (a hash of the Dockerfile and lockfiles), not by branch: a branch's own images go stale as the base moves on. Run `gh` from the worktree, which is where scripts start: elsewhere it resolves another repository.
- **Focused verify** (slow suites): run the tests for the files the branch changed (`git diff --name-only $WF_BASE...HEAD`), and leave the full suite to CI.
- **PR delivery** (client repositories): push `wf/$WF_RUN`, then `gh pr create` with a body that says what wf did (the run, each review's verdict and who decided it, what verify ran), then `gh pr checks --watch`. Exit 0 when checks pass, and 1 with the failures so the workflow goes back to build. Nothing from wf is committed to the client's repository. The client's own reviewers decide the merge.
- **PR review feedback** (a second workflow, started by hand): `wf run feedback --input pr=123 "address the review on #123"`, with `worktree base: ->(run) { <fetch the PR's head and return its sha> }`, a first script that writes the PR's review comments for dev to read (`gh api repos/{owner}/{repo}/pulls/<pr>/comments`), then build, review and verify as usual, and a delivery that pushes `HEAD` onto the PR's branch (`git push origin HEAD:<pr branch>`). The run changes code only. The owner replies to reviewers.

## 4. Check your work

Before you hand off:
- `wf where` names the new workflow, in the place the owner chose.
- The workflow loads. `wf run <name> "x"` refuses only with `not trusted ... wf trust <digest>`, not with a syntax or DSL error. Don't trust it yourself.
- Each script runs on its own, from a fresh worktree of the base branch: `git worktree add /tmp/wf-check $(git rev-parse HEAD)`, then run the setup script, the verify script (a Qt app's build and smoke test, a Rails app's focused tests) and the delivery script's dry run or refusal path (on a branch with nothing to deliver it should refuse, not push). Then `git worktree remove /tmp/wf-check`.
- Scripts in an external workflows repository are executable and committed there. Nothing wf-specific is left in a client's repository: `git status` there is clean.

## 5. Hand off to the owner

Tell the owner:
- where the workflow and its scripts are, and what each step does in one line;
- that they should review it and trust it, with `t` in `wf tui` or `wf trust <digest>` (the digest covers the workflow and every file it `require_relative`s);
- a first small, real request to try (a one-line fix or a README change), and the command: `wf run fix "<request>"`.

The owner decides whether to trust it. Never run `wf trust` yourself.
