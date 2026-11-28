# wf

Run a workflow (a Ruby file you write) by launching AI coding agents in herdr tabs. Everything is recorded as an append-only event log, and the run moves on when an agent posts a structured result.

```ruby
# workflow.rb
agent :dev, launch: "claude"

workflow :fix do
  step :build, by: :dev, prompt: "Implement the request."
end
```

```sh
wf run fix "add a copy-to-clipboard button"   # refused until trusted: prints the digest
wf where         # the project, workflow, state root and base branch wf uses here
wf trust <digest>
wf run fix "add a copy-to-clipboard button"
wf status        # projection of the latest run
wf show          # the run view: header, one row per step, sessions, anomalies, the last 20 events
wf show <run> <ref>   # one blob in full, by a step row's ref (or any *_ref in the log); 8+ char unique prefix
wf events        # the raw log (.wf/runs/<run>/events.jsonl)
wf resume <run>  # carry on a stale run (its runner died) from its log
wf agree <step> <script>   # a candidate fallback: script against the step's recorded results
wf clean [--dry-run]   # remove ended runs' worktrees, wf/<run> branches and tabs once their work is on the base
wf clean --force <run> # drop one ended run's worktree and branch anyway; prints the sha to recover it
```

## Install, and wf on any project

```sh
bin/install          # from this checkout: wf at ~/.local/bin/wf, with its own Ruby and gems
wf --version         # wf 0.2.0 (<commit>, installed <time>)
```

`bin/install` builds the gem and installs it, with its dependencies, into `~/.local/share/wf/versions/<version>-<commit>/` (`WF_PREFIX`), and writes a shim that runs it with the Ruby that ran `bin/install`, clearing any Bundler or `RUBYOPT` environment around it. So `wf` works the same in a project with no Ruby and in one that pins another. Agents and scripts get the installed `wf` first on their `PATH` (`WF_BIN_DIR`). `--local` installs the dependencies from that Ruby's gem cache, offline.

wf works on the git repository it is run in, its *project*:

```sh
$ wf where
project   acme/storefront  (from origin, git@github.com:acme/storefront.git)
workflow  ~/dev/kjlape/client-workflows/acme/storefront/workflow.rb  (external, trusted)
state     ~/.local/state/wf/acme/storefront-1a2b3c4d  (per checkout)
base      main  (origin's default branch)
```

- **Name**: origin's `owner/name`, or the top-level directory's name when there is no origin.
- **Workflow**: `workflow.rb` in the directory wf is run from, then at the repository's top level, then in each external workflows repository at `<repo>/<owner>/<name>/workflow.rb` (`<repo>/<name>/` with no origin). External repositories are listed in `~/.config/wf/config.toml` (`$XDG_CONFIG_HOME`), which wf reads only for `key = "string"` and `key = ["string", ...]`: `workflow_repos = ["~/dev/kjlape/client-workflows"]`. The repository's own wins. With none, wf refuses, names every place it looked and points at `wf skill`.
- **State**: `WF_STATE_DIR`; else an existing `.wf/` (in the run directory or at the top level, as this repository has); else `$XDG_STATE_HOME/wf/<owner>/<name>`, outside the repository, one root per project. Every root a run uses is noted under `$XDG_STATE_HOME/wf/projects/`, so `wf inbox` and `wf tui` list waiting runs from every project. Another project's run is shown as `<run>@<project>`, and anything done to it (answer, reply, dismiss, clean, resume) goes to that project's root.
- **Base**: origin's default branch (`refs/remotes/origin/HEAD`), else the checked-out branch.

A workflow reads its project as `project.name`, `project.base`, `project.checkout` (the main checkout) and `project.dir` (the workflow's own directory), at the top level and in its block; its agents and scripts get `WF_PROJECT`, `WF_BASE_BRANCH`, `WF_CHECKOUT` and `WF_WORKFLOW_DIR`. A script named by an absolute path under `project.dir` is pinned at run start, like `bin/test` in the worktree. `worktree base: project.base` starts each run from the base branch.

A run can take named inputs, read by the workflow as `inputs[:pr]` (strings) and passed to scripts as `inputs` in their JSON. They are recorded on `run.started` (only when there are any) and shown by `wf show`. `worktree base:` can be a callable that works out the base per run, called once at the start with the run's `inputs` and `project`; the ref it returns and the commit it resolved to are recorded on `worktree.created`, so a resumed run starts from the same place. In the TUI's start form, lines `--input name=value` before the request are inputs.

```ruby
worktree base: ->(run) { `bin/pr-head #{run.inputs.fetch(:pr)}`.strip }
```

```sh
wf run feedback --input pr=123 "address the review on #123"
```

Shared Ruby goes in helpers loaded with `require_relative "<a string literal>"` at the top level. wf reads the workflow and every file it loads before evaluating any of them, the trust digest covers them all, and what runs is the bytes that were hashed (`wf where` and the untrusted refusal list the files). A workflow with no helpers keeps its digest, the sha256 of `workflow.rb`. The TUI's `t` reviews each file.

An agent the mux never sees as an agent (herdr's status stays unknown through start-up) ends the run `agent_unseen` before its first turn, naming it, since wf could not tell when its turns end. A workflow that sets `limits turn_timeout:` (or a step's `turn_timeout:`) runs it anyway. Any agent CLI herdr sees works: `claude`, `codex`, `pi`.

`wf skill` prints an onboarding skill for coding agents, kept with wf so it matches the installed version. It has an agent read the project, ask the owner where the workflow should live, how it ships, who reviews and what the owner approves, then write the workflow and its scripts there and check them. `wf skill install` puts it at `~/.claude/skills/wf-onboard/` (`$CLAUDE_CONFIG_DIR`).

Runs share the state directory (`.wf/`, or `WF_STATE_DIR`) and can run side by side: each `wf run` claims a fresh run id by creating `.wf/runs/<run>/`, and holds `.wf/runs/<run>/lock` (an `flock`) until it ends. A run is live while some process holds its lock; a log that says running but whose lock no one holds is `stale`, in every view, and `wf answer` and an agent's `wf post` refuse it with `run <run> is not live (no runner holds its lock)`. The lock files are left behind when a run ends. While a runner from before per-run locks holds the old directory lock (`.wf/lock`), a new `wf run` refuses to start (`wf: a run is already live in this directory`).

To give each run its own git worktree (branch `wf/<run>` under `.wf/worktrees/`, shown in herdr as a workspace under the repo's), add one line at the top of `workflow.rb`:

```ruby
worktree                 # or: worktree base: "main"
```

The workflow block is plain Ruby, run when the run starts. `step` is the one primitive: it asks a collaborator to do something, waits for the recorded result, and returns it as `Result(step, exit, text, ref)` (`ref` is the id of the report it was read from). Sequence, loops and branches are ordinary Ruby. `exits:` lists the outcomes your Ruby handles (default `[:done]`); any other outcome ends the run blocked. Anything the runner must know ahead of time (agents, scripts, humans, `worktree`, `mux`) is declared at the top of the file.

A collaborator can be a script: its exit code decides the outcome (0 done, 2 escalate, anything else failed), its stdout is the result, and files it names by relative path (`bin/test`) are pinned at run start, so a verifier the agent edits is refused rather than run:

```ruby
script :tests, run: "bin/test"

workflow :fix do
  step :build,  by: :dev,   prompt: "Implement the request."
  step :verify, by: :tests                    # or exits: [:done, :failed] to handle a failure in Ruby
end
```

A second agent can follow the first. Each role runs in its own tab, as a fresh process, and both write to the same run log. A later agent's first prompt lists each earlier step's result under `## Earlier steps`, and with a worktree, `$WF_BASE` is the commit the run started from (`git diff $WF_BASE`):

```ruby
agent :dev,      launch: "claude"
agent :reviewer, launch: "claude"

workflow :fix do
  step :build,  by: :dev,      prompt: "Implement the request."
  step :review, by: :reviewer, prompt: "Review the change for correctness."
end
```

A tab that is reused (the same role in a later step) is sent only what was reported since its last turn, by someone else, under `## Earlier steps (new since your last turn)`. A result over 2000 characters is shown as its first 20 lines (at most 1,000 characters) and the path of the whole result, with a line telling the agent to read it.

To choose a turn's earlier results yourself, pass `shows:` a list of the `Result`s `step` returned. The section then lists exactly those, in that order, under `## Earlier steps (chosen for this step)`; `shows: []` shows none. It works for agent and owner steps (an owner step without it shows none, as before):

```ruby
loop do
  build = step :build, by: :dev, prompt: "Implement the request."
  tests = step :verify, by: :tests, exits: [:done, :failed]
  review = step :review, by: :reviewer, prompt: "Review.", shows: [build, (tests if tests.exit == :failed)].compact
  # …
end
```

A `Result` in a script's `input:` reaches the script's JSON as `{"step": ..., "exit": ..., "text_path": <path>}`, not its text.

In a run with a worktree, every step records the code it ran against: `step.commit` events, when it starts and when it reports, carry the branch's `commit` and the `base` its diff is read from (where the worktree's `base:` is now, the main checkout's `HEAD` by default). `wf show` prints `at <sha>` at the end of each step row. A script's JSON gets `commit` and `base` too, so a script that judges a diff reads `git diff <base>...<commit>` and gets the same answer when its step is replayed later.

A script can decide what it is sure of and hand the rest to an agent (the R3 rung of the hardening ladder). Declare its `fallback:`, and use it where the agent was, with the agent's `prompt:`, `exits:` and `shows:`:

```ruby
agent  :reviewer, launch: "claude"
script :precheck, run: "bin/review-precheck", fallback: :reviewer

workflow :fix do
  step :build, by: :dev, prompt: "Implement the request."
  review = step :review, by: :precheck,            # was by: :reviewer
                         prompt: "Review the change for correctness.", exits: [:approve, :changes]
end
```

The script runs first, with a script step's JSON on stdin. To decide, it exits 0 and prints a JSON verdict naming one of the step's exits, `{"exit": "approve", "text": "docs only"}`. The step's result is that exit and text, and the run goes on as if the agent had said it. To hand the step on, it exits 2, and its stdout is the note. Anything else also hands the step on, with wf's note saying why: stdout that is not a JSON verdict, an exit the step does not list (or `blocked`), any other exit code, a timeout, or a pinned file that changed. So a broken script only ever sends more work to the agent. The agent gets the step's prompt plus `<script> looked first and handed this step to you:` and the note, and its answer is the result (`step.escalated` records the hand-off). `wf show`, the TUI's run view and `wf inbox` say who decided: `script precheck`, or `reviewer, after precheck escalated`.

Before promoting a script, check it against what the agent actually decided:

```sh
wf agree review bin/review-precheck                       # exit 1 while any disagreement is not accepted
wf agree review bin/review-precheck --accept r-1866/review_1 "<why>"
```

`wf agree <step> <script>` replays every recorded result of the step (and of its numbered copies, `review_1`, `review_2`, ...) in the state directory. The script gets the input a script step gets, with the recorded commit checked out in a scratch worktree, and its answer is judged as a live fallback step would judge it. Only decisions count: an escalation goes to the agent, so it never disagrees. The report counts agreements and lists each disagreement with its diff and what the agent said. Results with no code to replay are skipped, with the reason. For logs from before `step.commit`, the commit is the one the delivery that followed names (`delivered <branch> to <target> at <sha>`), with the base from the target branch's reflog, so only results that were then delivered can be replayed. Accepted disagreements are kept next to the script, one `<run>/<step>  <why>` line each, in `<script>.accepted`. A step entered twice in one run gets `#2` on its key. `wf agree` never writes to a run, and runs no agent and opens no tab.

`halt "<why>"` ends the run blocked from the workflow's own Ruby (reason `halted`), and nothing after it runs. The message (a non-empty string, cut to 300 characters) is recorded on `run.ended` and shown by `wf status`, `wf show`, `wf inbox` and `wf tui`:

```ruby
workflow :fix do
  r = step :build, by: :dev, prompt: "Implement the request.", exits: [:done, :question]
  halt "dev asked: #{r.text}" if r.exit == :question
end
```

`entries(:step)` is how many times this run has entered a step, the current entry included (0 for one never entered). It is counted from the log, never from Ruby variables, so a loop can cap its own rounds:

```ruby
loop do
  halt "#{entries(:build)} rounds without delivery; over to the owner" if entries(:build) >= 3
  step :build, by: :dev, prompt: "Implement the request."
  # …
end
```

As a safety net, no run enters the same step more than 5 times: the run ends `blocked`, reason `step_limit`, before the extra entry, and the inbox, `wf show` and the TUI show why. `limits max_step_entries: 8` changes the cap from that point on, and `limits max_step_entries: nil` turns it off.

Inside its tab, the agent finishes a step with `wf done "<summary>"` or `wf blocked "<why>"` (or, for an exit its step offers, `wf post step.reported exit=<exit> "<text>"`).

A collaborator can be you. `human :owner` declares the owner, and a step `by: :owner` waits, with no timeout, until you answer. Answers are signed with your ed25519 key (under `$XDG_STATE_HOME/wf/owner/`), whose public half is bound to the run when it starts; an unsigned or wrongly signed owner event is ignored.

```ruby
human :owner

workflow :fix do
  loop do
    step :build,  by: :dev,      prompt: "Implement the request."
    step :review, by: :reviewer, prompt: "Review the change for correctness."
    ok = step :approve, by: :owner, prompt: "Ship it, or send it back?", exits: [:approve, :changes]
    break if ok.exit == :approve
  end
end
```

```sh
wf owner init                                       # once
wf answer changes "Rename copyBtn to copyButton."   # for the run waiting on you; --run <id> names one
wf answer approve "Ship it."
wf inbox                                            # what needs you, across runs; exit 1 if anything
```

Without `--run`, `wf answer` answers the one run waiting on you: live, with an owner step open and not yet answered, bound to your key (the inbox's `waiting` entries, from the same function). With none it refuses (`wf: no run is waiting on the owner in <state dir>.`). With several live runs waiting it refuses too, and prints one `wf answer --run <run> <exits>` line per waiting run, newest first, with the step and the first line of its question, ready to paste. Nothing is recorded either way. A run bound to another owner key is not counted.

`wf answer` is a thin wrapper over `Wf::Actions::Answer`, which the TUI uses too, so both answer with the same checks, codes and text.

`wf inbox` lists, newest run first: owner steps waiting for an answer (`waiting`, with the exact `wf answer` command, or `read-only` when the run is bound to another key), agents' open questions (`asked`, with the role, how long ago, the first line of the question and the exact `wf reply` command, or `read-only` likewise; a question already answered but not yet delivered is not listed), runs that ended `blocked` (reason and the first line of the last result text, such as `bin/deliver`'s refusal), and `stale` runs that the projection calls running but no runner holds, with the time of their last event and the command that resumes them (`(no runner holds this run; wf resume <run>)`). Questions and result text are cut to their first line, with `…` when more follows. It prints `nothing needs you` and exits 0 when empty.

`wf resume <run>` carries on a stale run: one the log says is running but whose runner died, so no process holds its lock. Run it from the same directory as `wf run`. It takes the run's lock, appends `run.started` with `cause: resume`, and runs the workflow's Ruby again with each step the log recorded answered from the log, never run twice, then goes on live from the step that was open. The Ruby that runs is the one the run was bound to (the blob `workflow.bound` names, under the usual trust check), not whatever `workflow.rb` says now. If the Ruby asks for a different step than the log recorded (another name, other exits, a block that ends or halts early), the run ends `blocked` with reason `diverged`, naming both steps. It refuses, writing nothing, a run that is live or has ended, an untrusted bound digest, a missing or foreign worktree, an owner key that is not the one the run bound, and a run that died during setup (before its first step); which step was open never matters. An open script step runs again from the start with the pins recorded at run start (`step <name>: the runner died while <command> ran; running it again`). An open owner step goes on waiting with no new prompt; an answer given while the run was stale was refused, so answer again. An open `wf ask` question is delivered when answered. An agent's open turn is picked up: the agent's tab is adopted (`session.opened` with `adopted: true`) and watched without typing the prompt in again; an agent that finished while no runner listened is reminded to post again, as for any turn with no result; a tab that is gone is opened again as a new tab, with every earlier result. `wf show` says `resumed <n>×` in the header of a run that was resumed.

A run is stale when its log says running but no process holds `.wf/runs/<run>/lock`, which is what a runner that was killed or crashed leaves behind.

Once you have dealt with a blocked run (delivered it by hand, say), `wf dismiss <run> [text]` takes it out of `wf inbox` and the TUI. It appends one owner-signed `run.dismissed` to that run's log, with the text as a note ("delivered by hand at 6f05b99"). The log still says why the run blocked: `wf status` still says `blocked` with its reason, and `wf show` adds a `dismissed:` line with the note. It refuses, recording nothing, a run that is not `blocked` (running, stale or `done`), a run already dismissed, and a run with no owner key bound (its workflow has no `human :owner`), since a dismissal could not be verified.

On a bounce, the next prompt lists the owner's text under `## Earlier steps`.

In a workflow with `human :owner`, an agent can also ask you something without ending its step. The turn prompt offers it:

```sh
wf ask "Use tabs or spaces?"          # (agent) records the question and returns at once
wf reply --run <id> "Spaces."         # (owner) signed, like wf answer
```

`wf ask` appends one `question.asked` and prints its event id. The agent may stop and wait, or keep working: while the question is open, its going idle is not a missing result, so the runner waits (no reminder, and no `turn_timeout` until the answer is delivered). Once you reply and the agent is idle, the runner types your answer into its tab (`## The owner's answer`, the question, your text, and the finish commands again), records `question.delivered`, and the turn goes on. `wf show` and `wf status` print the open question (`asked:    dev: Use tabs or spaces? (#9)`, then `answered, not yet delivered` or `delivered`).

A question belongs to the step it was asked in. If the agent reports first, or the run ends, the question closes, and a late `wf reply` is refused (`wf: run <run> has no open question (it was asked in step build, which has ended).`). A run has at most one open question; a second `wf ask` before the answer is delivered is refused (`wf: this run already has an open question (asked at #<seq>); wait for the answer`). `wf ask` is refused, recording nothing, outside a turn, from a role other than the turn's, in a run that is not live, from a script step (a script exits 2 to escalate instead), and in a run with no owner (`wf: this run has no owner to ask; if you cannot go on, run wf blocked "<why>"`). Without `--run`, `wf reply` answers the one live run whose open question is bound to your key (the inbox's `asked` entries, from the same function, `Views.asked_of_owner`). With none it refuses (`wf: no run has a question for the owner in <state dir>.`); with several it refuses too, and prints one `wf reply --run <run> "<text>"` line per run, newest first, with the step, the role and the first line of the question. Nothing is recorded either way. `wf reply` is a thin wrapper over `Wf::Actions::Reply`, which the TUI uses too. In `wf show` the open question also shows under its step row (`asked: <first line>`, then `answered` or `delivered`).

## wf tui

`wf tui` is where you work with wf: what needs you, live, and the answers to it. Run it in any terminal (a herdr tab of its own works well), in the directory you start runs from or with `WF_STATE_DIR` set:

```sh
wf owner init      # once; wf tui refuses with exit 64 without a key
wf tui
```

Without the TUI, `wf inbox` prints the same list once (for a status line or a script), and `wf show [<run>]` prints the run view.

The top line shows `owner <key_id>` and the state directory, then `live <n>` when any run is live. When a file under wf's `lib/`, or `exe/wf`, is newer than when the TUI started (a delivery merged, say), the top line ends with `wf changed on disk; R restarts`, with `live <n>` after it when there is room. Everything keeps working on the old code meanwhile. `R` (capital), anywhere but the answer form, restores the terminal and runs the same `wf tui` command line again in the same tab, on the new code; the selection is not kept. When the `workflow.rb` in the TUI's directory (the one `wf run` would read there) is not trusted, after a merged change to it say, the top line says `workflow.rb not trusted; t reviews`, after the out-of-date message when both apply. `t` on the inbox opens the pager on it, titled `workflow.rb  <first 12 of the digest>`: the digest in full, then `git log -p -1 -- workflow.rb` (the commit that last changed it, with its diff), and any uncommitted diff. `t` in that pager trusts it through the same `Wf::Trust#trust!` as `wf trust <digest>`, with the commit's short sha as the record's note, and the bottom line says `trusted workflow.rb (<first 12>)`; Esc closes it without trusting. If `workflow.rb` changed while you read it, nothing is trusted: the bottom line says `workflow.rb changed while you read it; t again` and the pager shows the new version. The inbox below it is `wf inbox`, re-read every second, with the selection held on the same run across redraws. To answer, select a `waiting` entry you own and press Enter: the form shows the question, the step's exits and a multi-line text box. A question too long for the screen is cut, and its last visible line says `[ctrl-o reads all <n> lines]`: Ctrl-O opens it in full in the pager (a gate step's diff, say), and Esc returns to the form with the text, the exit and any rejection as they were. Tab picks the exit, Ctrl-S submits through `Wf::Actions::Answer` (the same checks, codes, signature and event as `wf answer`), and Esc cancels without writing anything. A rejection stays on the form, verbatim; after an answer, `answered <run>: <exit>` shows on the bottom line and the entry goes away. An `asked` entry opens the reply form instead: the question in full and the text box, with no exits to pick; Ctrl-S submits through `Wf::Actions::Reply`, and `replied <run>` shows on the bottom line. Enter on a `blocked` entry opens the run's blocked text in the pager (its halt message, or its last result, such as `bin/deliver`'s refusal), titled `<run>  <step>  blocked: <reason>`; Esc returns to the inbox. Enter on a read-only (`waiting` or `asked`) entry, or a blocked one with no text, only says why. Enter on a `stale` entry asks above the bottom line, `resume <run>? (<step>, last event <age> ago)`, over `[y resume] [n cancel]`: `y` starts `wf resume <run>` in its own herdr tab (labelled `wf resume <run>`, in the TUI's directory), as `n` starts a run, and the bottom line says `resuming <run> in tab <id>`; a refusal `wf resume` would give (untrusted, ended, wrong key...) shows there instead, and without herdr it gives the shell command. `n` or Esc cancels. The run keeps running after the TUI quits. The same works on a stale row of the runs list (Enter; `v` still opens its view) and in a stale run's view (`r`).

`v` opens a run view: `wf show`'s screen, polled live (header, step rows, sessions, anomalies, event tail). Enter on a step row opens its result blob in a pager, so a long verify output or review reads in full. A run with an open question shows it as a row under the step it was asked in; Enter on that row opens the question and the answer in the pager. `a` there answers a waiting run you own, or replies to its question, and returns to the run view. `r` lists every run, newest first. The list shows every run in the state directory, so two live runs appear as two rows.

To finish with a run without a shell: `d` on a `blocked` entry (or on its run view) opens the dismiss form, titled `dismiss <run>  <step>  <reason>`, with the blocked text above a note, which may be empty. Ctrl-S dismisses it through `Wf::Actions::Dismiss`, the same checks and signed `run.dismissed` as `wf dismiss`; `dismissed <run>` shows on the bottom line and the entry leaves the inbox. A rejection stays on the form. `d` on any other entry says `only a blocked run can be dismissed`. `c` on the runs list or the run view cleans that one run as `wf clean` would, never with `--force`, and its line (`<run>: cleaned: ...` or `<run>: left alone: ...`, or `<run>: nothing to clean`) shows on the bottom line. The runs list shows a dismissed run as `dismissed`.

To start a run, press `n` on the inbox or the runs list. The `new run` form lists the workflows `workflow.rb` defines, in file order (Tab or left/right picks one), and its text box is the request; Ctrl-S starts it and Esc cancels. The workflows are loaded as `wf run` loads them: an untrusted `workflow.rb` refuses the form (`workflow.rb not trusted; t reviews`), a load error shows on the form verbatim, and an empty request is refused (`the request is empty`). The run starts in its own tab of the repo's herdr workspace, labelled `wf run <workflow>`, in the TUI's directory, running `<wf's exe dir>/wf run <workflow> '<request>'`. The TUI does not wait: the bottom line says `started wf run <workflow> in tab <tab id>`, and the run shows in the inbox and the runs list once its runner writes its first events. Its output is in that tab, which stays open after the command exits, so a run refused before it started still says why. It keeps running after the TUI quits. Without herdr, the form says `herdr is not running; start it in a shell:` and gives the `cd <dir> && wf run ...` command to paste; nothing starts.

While a TUI runs under herdr, each new `waiting`, `asked` or `blocked` entry pops a herdr notification (`wf: <run> <kind>`, with `<step>: <first line>` and the request sound), so you need not watch the TUI. An entry is its run, kind and step: a run that asks again in a later step notifies again, and none notifies twice. The entries already there when the TUI starts do not notify. Without herdr there are none, and a notification that fails is ignored. On the run view, `g` focuses the herdr tab of the selected step's agent (from the run's sessions). A human or script step says `no tab for <step>`, and a session whose tab has closed says `<role>'s tab is closed`.

| Where | Keys |
|---|---|
| inbox | `n` new run, `t` review an untrusted workflow.rb, up/down select, Enter answer, or read a blocked run's text (or say why not), or resume a stale run (then `y`/`n`), `d` dismiss a blocked run, `v` run view, `r` runs list |
| answer form | Tab or right/left pick the exit, Enter newline, Backspace, Ctrl-O read the question in full, Ctrl-S submit, Esc cancel |
| runs list | up/down select, Enter or `v` run view (Enter resumes a stale run, then `y`/`n`), `c` clean the run, `n` new run |
| run view | up/down pick a step, Enter its result, `g` the agent's tab, `a` answer, `r` resume (a stale run), `d` dismiss (a blocked run), `c` clean |
| pager | up/down, space or PgDn/PgUp, Home/End or `g`/`G`; `t` trusts, in the workflow.rb pager |
| everywhere | Esc back one level; `q` quits (except in the form, where it is text); Ctrl-C quits |

The bottom line is a bar of buttons, one per key it names (`[enter answer] [v run] ...`), so the TUI works on a phone over SSH without a keyboard. The TUI turns on the terminal's mouse reporting, so a tap (or a click) on a button sends its key, the gap after a button counts as part of it, and a tap on a notice clears it. A tap on an `error:` line hides that error and brings the buttons back. It stays hidden while polls keep hitting the same error, and shows again if the error changes or comes back after a good poll. A swipe or the wheel sends up/down. On a narrow screen the bar wraps onto more rows and the body above it gets shorter. Under 60 columns each inbox and runs-list entry gets taller: its first line, a detail line (the question, the blocked text, or the run's state and step) and a gap. A tap on an entry selects it and a second tap opens it, as Enter does. That works on a wide screen too, where entries stay one row. On the answer and start forms a tap on an exit or a workflow picks it. With mouse reporting on, most terminals select text only with Shift held.

The layers are `Wf::Tui::App` (pure state and `update`), `Wf::Tui::Frame` (the screen as exact-size lines, which the tests read instead of a terminal), `Wf::Tui::Input` (keys and taps over `tty-reader`), `Wf::Tui::Buttons` (the footer bars and where a tap lands) and `Wf::Tui::Painter` (the only escape-code writer; it overwrites, never clears). The view models under `lib/wf/views/` are gem-free and shared with `wf inbox` and `wf show`. The TUI reads the store and writes only through the owner write path; it never talks to the runner. `test/tui_end_to_end_test.rb` drives the real loop with scripted keys through AT-7's bounce and approval.

## Working on wf: cycles (repo helper)

`bin/cycle` is a DX helper for this repo, not part of wf. It runs a cycle's iterations (`cycles/<cycle>/NN-*.md`; shipped cycles move to `cycles/archive/`, which `bin/cycle` does not list) through the dogfood workflow:

```sh
bin/cycle use run-limits     # set the current cycle (saved in tmp/cycle)
bin/cycle                    # its iterations and their Status:, with > on the next one
bin/cycle run next           # wf run fix "Build cycles/archive/run-limits/01-halt.md. Read …/00-overview.md first."
bin/cycle run 2 --gated      # wf run gated, so you approve before delivery
bin/cycle run 1 -n           # print the command instead of running it
bin/cycle run all            # wf run cycle run-limits: every iteration, unattended
```

It refuses to re-run an iteration whose `Status:` says done, unless you pass `--force`.

`bin/cycle run all` starts the `cycle` workflow in `workflow.rb`: one run that picks the next iteration (`bin/cycle pick`, a pinned script step), builds, reviews, tests and delivers it, and repeats until every iteration is done. It asks the owner, through the inbox, the TUI or `wf answer`, when:
- an iteration's `Status:` says it waits on the owner (`checkpoint_N`: `done`, `build`, `again` or `stop`; `done` runs `bin/cycle mark`, which sets the slice's `Status:` to `done (<your text>).` and commits it, then delivers that commit; a slice run by hand is not offered `build`);
- dev runs `wf blocked` with a question (`question_N`: `continue` with your answer, or `stop`);
- 3 rounds have not delivered (`rounds_N`: `continue` or `stop`);
- `bin/deliver` refuses for the delivery gate (`gate_N`: `merge` or `stop`, see below);
- `bin/deliver` refuses otherwise or fails (`undelivered_N`: `retry` or `stop`).

Review in all three dogfood workflows (`fix`, `gated`, `cycle`) is `bin/review-precheck` with the reviewer as its `fallback:`. The pre-check decides only by the shape of the diff: an empty one goes back with `changes` (nothing was committed), one of only Markdown that changes no `Status:` line is approved, and everything else goes to the reviewer with the pre-check's note. A `Status:` line stays with the reviewer, because it is where a slice says what it promised (r-1866's review_4 asked for the numbers its line left out). Check a change to its rules with `wf agree review bin/review-precheck`. To give review back to the reviewer alone, set the review steps' `by:` to `:reviewer`.

`bin/deliver` is the gate all three dogfood workflows end with. It fast-forwards `master` in the main checkout to the run's branch (exit 0, `delivered <branch> to master at <sha>`), or refuses with exit 2 and `not delivered: <why>` (uncommitted changes, the main checkout not on `master`, nothing to deliver, a change to `workflow.rb` or `bin/`). Deliveries take turns: it holds `flock` on `<git common dir>/wf-deliver.lock` from its first check to the end of the merge, and after 60 seconds of waiting (`WF_DELIVER_LOCK_WAIT`) it fails with `not delivered: another delivery held the lock for 60s`, exit 1. It needs util-linux `flock` on `PATH`. A branch that `master` has moved past is not refused but reported as behind (`behind: master moved to <sha> since the branch left it; rebase onto master and test again`, exit 2, checked before the gate). `fix`, `gated` and `cycle` then go back to build: dev rebases onto master, and review, tests (and in `gated` the owner's approval) run again. That round counts toward the 3-round cap. In `fix` and `gated`, any other refusal or failure halts the run with `deliver <exit>: <bin/deliver's words>`. In `cycle`, it asks `undelivered_N`.

A change to the gate is the owner's to merge, and they can do it from the TUI. When `bin/deliver` refuses one, it prints the refusal line, then the gate diff (`git diff master...HEAD -- workflow.rb bin/`), cut at 200 lines with a note giving the full command. When the change edits `bin/deliver` itself, the runner refuses the pinned script instead (`wf: not run: bin/deliver ... changed since the run started`), before `bin/deliver` can print anything, so the run first runs the `gate_diff` step (`gate_diff_N`): the main checkout's `bin/gate-diff`, which prints the same gate diff (or `no gate change`) from the run's worktree, cut at 200 lines the same way. Either way, `fix` and `gated` ask the owner `gate` (`gate_N` in `cycle`): its prompt starts `This change touches the delivery gate; read it before you merge:`, then deliver's text (the refusal line and `gate_diff`'s output after a pin refusal). `stop` halts with `the owner stopped the run at the gate`, and nothing is merged. `merge` runs the `deliver_gate` step (`deliver_gate_N`): the main checkout's `bin/deliver --gate`, which is master's, already trusted, and not pinned to the branch's copy. `deliver_gate` and `gate_diff` find the main checkout from the launch context's `repo_root` (the repository's top level, wherever in it `wf run` started), shell-quoted. `--gate` skips only the gate refusal; every other check and the lock still hold. It prints `delivered <branch> to master at <sha> (gate change approved by the owner)`, and when `workflow.rb` changed, `trust it: wf trust <digest>`: run that before the next run. `done` ends the round as a delivery does, `behind` goes back to build, and anything else halts with its text. Only the trusted workflow calls `--gate`, and only after the owner's signed `merge`. In `fix` and `gated`, a build or review that reports `blocked` asks the owner `unblock`: `retry` goes round again (a round toward the cap, with the owner's text in dev's next build), `stop` halts with `the owner stopped the run at <step>`.

Each reviewer sees only its iteration's diff (`git diff master...HEAD`, from the merge base, so a rebase does not pull in the other run's commits). The run holds its own lock until the cycle ends; other runs can start beside it. `bin/cycle` lives in `bin/` because the cycle workflow runs it, so `bin/deliver` refuses to deliver a change to it, like any other change to the gate, and the run asks the owner `gate_N`.

## Tests

The dev toolchain (Ruby and herdr) is pinned to exact versions in `mise.toml` and locked, with each platform's download URL and checksum, in `mise.lock`; the gems are locked in `Gemfile.lock`. `mise install` then `bundle install` sets it up. After changing a version in `mise.toml`, run `mise lock` and commit both files.

```sh
rake            # unit tests + acceptance tests (fake adapter, fake clock, no network)
rake at         # acceptance tests only (acceptance/NNN-*/)
rake smoke      # real herdr, stub agent, no model; skips when herdr is absent
```

See `wf-dev-brief.md` for the design, and `ITERATION-5.md` for the parts of it (the edge table, `on`/`requires:`/`judge`, the static graph checks) that plain Ruby replaced. `DECISIONS.md`, `LEAKS.md` and `SPIKES.md` record what each iteration decided and found.
