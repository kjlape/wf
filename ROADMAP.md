# Roadmap

Written 2026-11-17, after the TUI MVP cycle. Each cycle is planned under `cycles/<name>/`: an overview plus iterations sized for one `wf run fix` (or `wf run gated`). Run them in order, and let dogfooding reorder 5 to 9. Numbers are the original order; done cycles move to the table above, and their plans to `cycles/archive/<name>/`.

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

## Next

| # | Cycle | Adds | Size | Why |
|---|---|---|---|---|
| 6 | **Signed runner events** | A runner key signs runner events, and they are verified like owner events. Possibly also trust for the scripts a workflow runs (brief §16) | M | Closes LEAKS §17: today anyone who can write the log can append runner events that move a run |
| 9 | **Hardening and promotion** (`pitches/hardening-and-promotion.md`, pitched) | Replay recorded inputs through the old and new version of a step and list where they disagree, then promote one LLM decision (for example the reviewer's verdict) to a script | L | The brief's long-term payoff (its iteration 9). It needs recorded runs to replay |
| 10 | **Mobile TUI, part 2** | Inbox and runs-list entries 2–3 rows tall (the first line plus a detail line and a gap), so a tap selects an entry and a second tap opens it; only on a narrow screen (under about 60 columns), so the desktop view stays dense. Possibly tappable exits and text box on the answer form | S | Part 1 made the TUI usable on a phone, but a one-row entry is hard to hit, and up/down buttons are a slow way to pick one |
