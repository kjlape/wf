# Cycle: decoupling, part 1 (core)

Status: done (01–09 built on branch `decoupling-core`; the one open check, the installed wf running this repository's `fix` from outside this checkout, was met by cycle mvp-closeout's own run, r-6a60). Written 2026-11-28. Roadmap cycle 2, part 1 (`pitches/decoupling.md`, "Part 1: core"). Built directly on the `decoupling-core` branch, one commit or more per iteration, test-first. No `wf run`: the iterations change how wf finds its workflow and state, which a run of this repository's workflow depends on.

## Goal

wf no longer assumes it is run on itself: it finds a project's workflow (in the repository or in an external workflows repository), keeps state outside the repository, tells the workflow about its project, takes named run inputs and a per-run worktree base, trusts every Ruby file a workflow loads, shows one inbox across projects, works with an agent CLI other than `claude`, installs on the owner's `PATH` with its own Ruby, and ships `wf skill`.

## Decisions (made while building; recorded in DECISIONS)

- **A project is the repository wf is run in**, named by origin's `owner/name`, or by the top-level directory's name when there is no origin. Outside a git repository wf refuses (the pitch's No Go).
- **The in-repo workflow is `workflow.rb` in the directory wf is run from, then at the repository's top level.** The first is today's rule, so this repository is unchanged.
- **An external workflow is `<workflow_repo>/<owner>/<name>/workflow.rb`** (or `<workflow_repo>/<name>/workflow.rb` for a project with no origin). `~/.config/wf/config.toml` (`$XDG_CONFIG_HOME`) is read with a small parser that accepts only `key = "string"` and `key = ["string", ...]`, and refuses anything else by line: no TOML gem.
- **State root**, first match: `WF_STATE_DIR`; an existing `.wf/` at the repository's top level (or in the run directory, as today); else `$XDG_STATE_HOME/wf/<owner>/<name>`. Every root wf uses is noted in `$XDG_STATE_HOME/wf/projects/`, so the inbox can find it.
- **Base branch**: origin's default branch (`refs/remotes/origin/HEAD`), else the checked-out branch. `worktree`'s default base stays `HEAD`; a workflow names `project.base` to mean the project's base branch.
- **Named inputs** are recorded on `run.started` as `inputs`, only when there are any, so a run without inputs writes exactly the events it wrote before.
- **A per-run base** is `worktree base: ->(run) { ... }`, called once at run start with the run's inputs; the ref it returns and the commit it resolves to are recorded on `worktree.created` as today (`base`, `head`).
- **Trust over loaded files**: a workflow loads helpers with `require_relative "<literal>"`. wf reads those files before evaluating anything, follows them, and the digest covers the bundle. A workflow with no helpers keeps today's digest (sha256 of `workflow.rb`). What runs is the bytes that were hashed.

## Iterations

| # | Iteration | Delivers | Status |
|---|---|---|---|
| 01 | project and `wf where` | `Wf::Project`: name, in-repo or external workflow, state root, base branch; `wf where`; the refusal that names both places and `wf skill` | done |
| 02 | every command on the project | `run`, `resume`, `answer`, `reply`, `inbox`, `tui`, `show`, `status`, `events`, `clean`, `agree`, `dismiss` use the project's workflow and state root; roots are noted for the inbox | done |
| 03 | the workflow learns its project | `project` in the workflow (name, base, checkout, dir), `WF_BASE_BRANCH`, `WF_CHECKOUT`, `WF_WORKFLOW_DIR` for agents and scripts; scripts named by absolute path under the workflow's directory are pinned | done |
| 04 | named inputs and a per-run base | `wf run <wf> --input k=v <request>`, inputs in the TUI's start form, `inputs` in the workflow and scripts, `worktree base:` as a callable, the run view showing inputs and base commit, resume from the same place | done |
| 05 | trust over loaded files | `require_relative` helpers in the digest; untrusted when any changes; the TUI's `t` lists every file | done |
| 06 | one inbox across projects | `wf inbox` and the TUI list runs from every noted root, labeled with the project; actions go to that entry's root | done |
| 07 | an agent CLI besides `claude` | a non-`claude` agent (codex or pi) turn end to end; an agent wf can't see fails at its first turn, naming it | done (pi, r-c3d0 in a scratch repo) |
| 08 | installed once | `bin/install`: wf on `PATH` with its own Ruby; agents' `wf` is the installed one; `wf --version` says the version and commit | done |
| 09 | `wf skill` | the onboarding skill text; `wf skill`, `wf skill install` | done |

## Done check (pitch, Part 1)

| Check | Where it stands |
|---|---|
| the installed wf runs this repository's `fix` from outside this checkout | met: cycle mvp-closeout ran as one `wf run cycle` from the installed wf (`bin/install`), not this checkout's `exe/wf`, in this repository (r-6a60); r-8910, the first real run from the installed wf, had failed on `rake` until the shim kept the project's Ruby environment (DECISIONS) |
| `wf where` resolves a client repository (external) and a Qt app (in-repo) | tested (`test/project_test.rb`); on a real client repository and two personal apps it names each and refuses for want of a workflow |
| the inbox shows waiting runs from two projects | tested (`test/inbox_projects_test.rb`) |
| a changed helper makes a workflow untrusted | tested (`test/trust_bundle_test.rb`) |
| a run started with an input builds on a base worked out from it; the run view shows both | tested (`test/run_inputs_test.rb`) |
| a non-`claude` agent completes a turn | pi, r-c3d0, in a scratch repository |
| `wf skill` prints the skill and `wf skill install` installs it | tested (`test/skill_test.rb`, and from the installed shim in `test/install_test.rb`) |
