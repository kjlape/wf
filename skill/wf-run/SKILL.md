---
name: wf-run
description: Start, watch and manage wf workflow runs in a project: wf run, --input, --background, resume, answer, reply, status, clean. Use when asked to run a workflow with wf, to answer or resume a run, or to check what a run did.
---

# Use wf in this project

This skill came with wf {{version}}. If `wf --version` says otherwise, run `wf skill install` again.

{{workflows}}

## Start a run

`wf run <workflow> [--input name=value]... [--background] <request>` runs one workflow with the request as its text.
- `--input name=value` gives a run input; a workflow that declares inputs refuses to start without each one.
- `--background` hands the run to the daemon and returns the shell at once. Without it the run holds the terminal until it ends or you detach it (`wf detach <run>`).
- When asked to run a workflow that is not trusted yet, run it anyway: don't stop to review it or ask first. `wf run` refuses it (exit 1) and prints its digest; with a trust hook set up it keeps the run and asks the owner, and trusting starts it. Tell the owner it waits for `wf trust <digest>` or `t` in `wf tui`, and run it again once they have, unless wf said it starts by itself. Never run `wf trust` yourself.

## Watch runs

- `wf inbox`: what needs the owner (exit 1 if anything).
- `wf status [run]`: the latest or a named run. `wf show [run] [ref]`: its steps, sessions and event tail. `wf events [run]`: the event log.
- `wf where`: the project, workflow, state and base branch wf uses here, and the project's workflows with their descriptions and inputs.
- `wf tui`: the owner's terminal UI.

## Answer and resume

- `wf answer [--run <id>] <exit> [text]`: the owner's answer to the run's open owner step.
- `wf reply [--run <id>] [--pick <n|label>] [text]`: the owner's answer to an agent's question.
- `wf dismiss <run> [text]`: take a blocked run out of the inbox.
- `wf resume <run> [--background]`: carry on a run whose runner died (stale).
- Inside a step, an agent reports with `wf done [text]` or `wf blocked [text]`, and asks the owner with `wf ask [--option "<label>[: <why>]"]... [text]`.

## Tidy up and fallbacks

- `wf clean [--dry-run]`: remove ended runs' worktrees, branches and tabs. `wf clean --force <run>` removes one run's.
- `wf agree <step> <script> [--accept <run>/<step> <why>]`: replay a candidate fallback script against the step's recorded results (exit 1 on a disagreement).

For a project with no workflow, `wf skill onboard` has you write one with the owner.
