# Roadmap

Written 2026-11-17, after the TUI MVP cycle. Each cycle is planned under `cycles/<name>/`: an overview plus iterations sized for one `wf run fix` (or `wf run gated`). Run them in order, and let dogfooding reorder 4 to 8.

## Done

| Cycle or iteration | Delivered |
|---|---|
| Iterations 1–5 (`wf-dev-brief.md`, `ITERATION-4.md`, `ITERATION-5.md`) | The walking skeleton, worktrees, script steps, a second agent, plain-Ruby workflows with `step`, `human :owner` and signed owner answers |
| `AUTO-DELIVER.md` | `bin/deliver` and the `fix` / `gated` dogfood workflows |
| `cycles/tui-mvp/` | `wf inbox`, `wf show`, `wf tui` (inbox, answer form, run view, end-to-end test) |
| `cycles/run-limits/` | `halt "<why>"`, `entries(:step)`, the default `max_step_entries` cap (5), and a 3-round cap in the dogfood workflow |

## Next

| # | Cycle | Adds | Size | Why |
|---|---|---|---|---|
| 1 | **Run limits and `halt`** (`cycles/run-limits/`, done) | `halt "<why>"` from Ruby, `entries(:step)`, and a default cap on how often a run re-enters a step | S | The `fix` loop has no owner in it. A reviewer that keeps answering `changes` makes dev rebuild forever, spending tokens without limit |
| 2 | **Run lifecycle and housekeeping** (`cycles/run-lifecycle/`) | `wf clean` for runs that were delivered (worktrees and branches: 13 and 221 MB on 2026-11-17). The lock records its run id, which fixes stale detection per run and `wf answer` posting to a crashed older run. Agent steps record `script: false`, which closes the legacy gap in LEAKS §17. A live refusal test of `bin/deliver` | S | Small leftovers, each one a fix run |
| 3 | **Agents ask the owner mid-turn** | `wf ask "<question>"` from an agent or a script, shown in the TUI, with the answer typed back into the agent's tab when it is idle. It is not blocking, because Claude's Bash tool times out on long commands | M | Anyone can ask an authorized human, not only the workflow at a step boundary |
| 4 | **TUI v2** | Reading only new log lines or watching the directory, cursor movement and paste in the text box, wide characters, several state directories, herdr notifications, jumping to an agent's tab, starting runs | M–L | The MVP's list of what it lacks (`cycles/tui-mvp/00-overview.md`) |
| 5 | **Signed runner events** | A runner key signs runner events, and they are verified like owner events. Possibly also trust for the scripts a workflow runs (brief §16) | M | Closes LEAKS §17: today anyone who can write the log can append runner events that move a run |
| 6 | **Resume after the runner dies** | Re-run the workflow's Ruby, answering each `step` from the log, and adopt the existing tabs (`adopted: true`) | M–L | Today a crashed runner means starting over |
| 7 | **Step inputs and prompt shaping** | Ruby-built prompts from earlier results, choosing which earlier steps a prompt shows, and long results delivered as file paths instead of cut at 2000 characters | S–M | Prompts carry test dots, and reviews get cut |
| 8 | **Hardening and promotion** | Replay recorded inputs through the old and new version of a step and list where they disagree, then promote one LLM decision (for example the reviewer's verdict) to a script | L | The brief's long-term payoff (its iteration 9). It needs recorded runs to replay |
