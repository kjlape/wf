---
name: wf-migrate
description: Migrate a project's wf workflow from wf {{from}} to wf {{to}}. Use when wf warns that a workflow.rb is pinned to an older wf, or when asked to upgrade a workflow to a newer wf.
---

# Migrate a workflow from wf {{from}} to wf {{to}}

`wf migrate {{from}} {{to}}` printed this skill. It lists what changed for workflows in each wf version after {{from}}, up to and including {{to}}, oldest first.

1. Run `wf where`. It names the project's `workflow.rb` (in the repository, or in an external workflows repository) and the wf version that file is pinned to (`wf_version`). Work on that file and the files it `require_relative`s.
2. Do every section below, in order. Each one says what to look for and what to change. When a section's pattern isn't in this workflow, skip that section.
3. Set the pin to the new version: `wf_version "{{to}}"`, near the top of `workflow.rb` (add the line if there is none). That records that the workflow was migrated.
4. Check that the workflow loads. Running `wf where` or `wf run <workflow> "x"` should refuse only with `not trusted ... wf trust <digest>`, not with a syntax or DSL error. Don't trust it yourself.
5. Commit the change where the workflow lives. Then tell the owner what you changed, section by section, and that they need to review and trust the new digest (`t` in `wf tui`, or `wf trust <digest>`). Never run `wf trust` yourself.

{{steps}}
