# Cycle: step inputs and prompt shaping

Status: done (01–03 r-1866, one cycle run; 04 r-cc68, a one-slice `wf run gated`). Written and closed 2026-11-18. Roadmap cycle 8 (`ROADMAP.md`). 04's check 2, a two-slice cycle run, was not done; 04's `Status:` gives the one-slice run's numbers instead.

## Goal

A turn prompt carries what the agent needs from earlier steps, once, whole, and nothing else. Today `## Earlier steps` (LEAKS §13) lists every completed step's result in every agent turn, oldest first, each cut at 2000 characters. That was right for the first two-step runs. In a cycle run it is not.

What r-2d68 (cycle 5, slices 01–06 in one run) shows:

- **Prompts grow with the run, and say it all again.** The 14 agent prompts grew from 1,158 to 25,161 bytes. dev and the reviewer each keep one tab for the whole run (`Runner#session_for`, DECISIONS: "a later step of the same role reuses that session"), so dev's seventh prompt repeats six slices of results it has already been sent. That cost grows with the square of the run's length, and cycle runs are getting longer.
- **Most of it is noise.** Each `verify_N` result is about 650 bytes, almost all of them test dots, and it goes to every later turn. So do every `pick_N` and `deliver_N` line. The reviewer of slice 6 reads slice 1's build summary.
- **Long results get cut.** `review_5` was 2,148 characters and was cut at 2000. The path to the full text is in the prompt, but the cut text is the part the agent reads.

What is already there, and stays: the workflow's Ruby can already build a prompt from earlier results (`workflow.rb` puts `shipped.text` and `said.text` into owner prompts), and a script step already takes `input:` (DECISIONS, cycle 5). So "Ruby-built prompts" needs no new code. This cycle adds only what plain Ruby cannot do on its own: a way for the workflow to say which earlier results a turn shows, a default that stops sending repeats, and a whole long result.

The cycle is complete when:
1. A reused session's turn shows only the results it has not been shown yet. A new session is shown all of them, as now.
2. A result over the limit is never cut. The prompt gives its path, its size and its opening lines, and tells the agent to read the file.
3. A step can name the earlier results its turn shows (`shows: [build, review]`, the `Result`s the workflow's Ruby already holds), which replaces the default. `shows: []` shows none.
4. A real `wf run cycle` of two or more slices runs with the new defaults and a `workflow.rb` that uses `shows:`, and its last agent prompt is no bigger than its first slice's prompts (r-2d68's last was 25 KB).

## How the cycle runs

The same rules as `cycles/archive/tui-mvp/00-overview.md`, "How the cycle runs":
- one `wf run fix` per iteration, in order;
- touch only `lib/`, `test/`, `exe/`, `acceptance/` and the docs, never `workflow.rb` or `bin/` (04 changes `workflow.rb`, and the owner merges that by hand at the gate);
- test-first, with a commit per step;
- the prompt is built in `Render`, which stays pure: the runner reads the log and hands `Render` plain data, as `earlier_steps` does now;
- set the iteration's `Status:` line when it is done, and record small choices in DECISIONS. LEAKS §13 gets an addendum for each change to `## Earlier steps`.

```sh
bin/cycle use prompt-shaping
bin/cycle run next     # one iteration, or:
bin/cycle run all      # every iteration in one unattended run (04 stops at an owner checkpoint)
```

**AT rule:** AT-1 to AT-8 must pass unchanged. AT-6 and AT-7 check earlier results with `prompt_includes`. Under 01 they still hold, since every result they check is new to the turn that shows it. If an iteration finds it needs to change one, it stops and asks with `wf ask`. 01 adds AT-9.

## Iterations

| # | Iteration | Delivers |
|---|---|---|
| 01 | [only what is new](01-only-what-is-new.md) | `## Earlier steps` in a reused session lists only the results reported since that session's last turn, other than its own. A new session gets all. AT-9 |
| 02 | [whole results](02-whole-results.md) | A result over the limit is never cut. The prompt gives its path, size and opening lines, and says to read the file |
| 03 | [`shows:`](03-shows.md) | `step ..., shows: [build, review]` picks the turn's earlier results from `Result`s the Ruby holds. `[]` shows none. The `Result` gains the reference that makes this work |
| 04 | [a cycle run that stays small](04-a-cycle-run-that-stays-small.md) | `workflow.rb` uses `shows:` (review shows only its build, and a passing verify goes nowhere). A real two-slice `wf run cycle` is measured against r-2d68. The owner merges the gate change by hand |

01 and 02 are independent. 03 builds on 01's choice of results, since `shows:` replaces it. 04 needs all three.

## Decisions for the owner

### A. What "new" means in a reused session (non-blocking)

- **A1 (recommended): results the runner accepted after this session's last `turn.started`, other than the ones this role reported.** The tab already holds everything sent to it, and the agent wrote its own reports. This is worked out from the log (the session's `session.opened` and `turn.started` seqs against each `step.reported`), so a resumed run (cycle 7) gets the same answer. The section's header says so: `## Earlier steps (new since your last turn)`, with one line: `Results you were shown before are not repeated; wf show $WF_RUN lists them all.`
- **A2: keep a per-session list of what was shown, in a new event.** It says exactly what was sent, but it adds an event type for something the log already implies.

### B. What a long result looks like in the prompt (non-blocking)

- **B1 (recommended): its first 20 lines (and at most 1,000 characters), then `[wf: <n> characters in all; read the whole result: <path>]`.** The agent sees what the result is about and reads the rest with its own tools. Nothing is cut where nobody can tell.
- **B2: the path and size alone.** A shorter prompt, but the agent has to read every long result to know whether it matters.

The limit stays 2000 characters. A result at or under it is shown whole, as now.

### C. What `shows:` takes (non-blocking)

- **C1 (recommended): a list of the `Result`s that `step` returned** (`shows: [build, review]`). It is plain Ruby: the workflow already holds these values, and choosing among them is ordinary code (`shows: [build, (tests if tests.exit == :failed)].compact`). Each `Result` gains a `ref` (its `step.reported` event id), so the runner shows exactly that report, even when a step of the same name ran several times.
- **C2: step names** (`shows: [:build_1, :review_1]`). Shorter to write, but a name that ran several times is unclear, and it is a second way to name what Ruby already holds.

### D. Scripts (non-blocking)

Recommendation: `shows:` is for agent and owner turns only. A script already takes `input:`, and a `Result` placed in `input:` reaches the script as `{step, exit, text_path}`, not its text, so a script's JSON stays small (brief seam 4: "to scripts as JSON"). That is a few lines in 03. The alternative, leaving `Result`s out of `input:`, means a script that needs a long result gets it pasted into its JSON.

### E. Test dots (non-blocking)

Recommendation: leave `bin/test` alone. Once 04's `workflow.rb` shows a verify result only when it failed, the dots reach a prompt only next to a failure, where they are harmless. Quieting `rake test` is a `bin/` change for its own `wf run gated`, if it still matters after 04.
