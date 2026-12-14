---
name: wf
description: wf runs project workflows (agents, scripts and the owner's approvals, logged step by step). Use when the project has a workflow.rb or mentions wf, when asked to run, resume or answer a wf run, or to set wf up. Points at the onboarding and run skills.
---

# wf

This stub came with wf {{version}}. wf runs a project's workflow: a Ruby file the owner trusts that asks coding agents, scripts and the owner to do steps and records each one.

- To set wf up for a project, write its workflow with the owner: run `wf skill onboard` and follow it.
- To start, watch and answer runs of the project's workflows: run `wf skill run`. It lists this project's workflows and their inputs.

`wf skill install` installs this stub, the onboarding skill and the run skill under `~/.claude/skills` (`$CLAUDE_CONFIG_DIR`).
