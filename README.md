# wf

Run a workflow (a Ruby file you write) by launching AI coding agents in herdr tabs or tmux windows. Everything is recorded as an append-only event log, and the run moves on when an agent posts a structured result.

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
wf detach <run>  # move a run a terminal holds into the daemon, without ending it
wf agree <step> <script>   # a candidate fallback: script against the step's recorded results
wf clean [--dry-run]   # remove ended runs' worktrees, wf/<run> branches and tabs once their work is on the base
                       # or pushed (a remote-tracking ref has the branch's head, e.g. an open PR's)
wf clean --force <run> # drop one ended run's worktree and branch anyway; prints the sha to recover it
                       # (either runs the workflow's cleanup first, if the run's log has none;
                       # on a stale run, it also ends the run as abandoned)
```

## Install, and wf on any project

```sh
brew install kjlape/tap/wf   # macOS or Linux, with Homebrew; brew upgrade wf to update
curl -fsSL https://github.com/kjlape/wf/releases/latest/download/install.sh | sh
                     # without Homebrew: needs Ruby 3.3+ (or mise); wf self-update to update
bin/install          # from this checkout: wf at ~/.local/bin/wf, with its own Ruby and gems
wf --version         # wf 0.10.0 (<commit>, installed <time>)
wf self-update       # the latest release, beside this one (--to <version> to go back)
wf migrate           # after an upgrade: the steps from the workflow's wf_version to this wf, as a skill
```

`bin/install` builds the gem and installs it, with its dependencies, into `~/.local/share/wf/versions/<version>-<commit>/` (`WF_PREFIX`), and writes a shim that runs it with the Ruby that ran `bin/install`, clearing any Bundler or `RUBYOPT` environment around it. So `wf` works the same in a project with no Ruby and in one that pins another. Agents and scripts get the installed `wf` first on their `PATH` (`WF_BIN_DIR`). `--local` installs the dependencies from that Ruby's gem cache, offline. `bin/install-gem <wf.gem> [--build <label>] [--local]` does the same from an already-built gem with no git or checkout (what a release installs from); the build is labelled `release` unless told otherwise. Both go through `Wf::Install` (`lib/wf/install.rb`). `install.sh` (the `curl | sh` above, a release asset) finds a Ruby 3.3 or newer (`WF_RUBY`, else `ruby` on `PATH`, else one mise installs), fetches the release's `wf.gem` (`WF_VERSION` for one other than the latest), checks it against its `wf.gem.sha256`, and installs it with the `Wf::Install` inside it, as `bin/install-gem` would; `WF_GEM_CACHE` names a directory of dependency `.gem` files for an offline install. An installed wf updates itself with `wf self-update`: the latest release's `wf.gem`, checked against its `wf.gem.sha256`, from `$WF_RELEASES` (default `https://github.com/kjlape/wf/releases`, at `latest/download/` or `download/v<version>/`), installed beside the running one (offline from its gem cache when the dependencies have not changed). Older versions stay, so `wf self-update --to <version>` goes back. A checkout is updated with `git pull` and `bin/install`.

wf works on the git repository it is run in, its *project*:

```sh
$ wf where
project   acme/storefront  (from origin, git@github.com:acme/storefront.git)
workflow  ~/dev/client-workflows/acme/storefront/workflow.rb  (external, trusted)
workflows fix  (Build a change from a request and deliver it)
          update  (Update a dependency from a PR; inputs: pr)
state     ~/.local/state/wf/acme/storefront-1a2b3c4d  (per checkout)
base      main  (origin's default branch)
```

- **Workflows**: once the file is trusted, `wf where` lists its workflows, each with its `description:` and inputs when it declares them. `wf run` with no workflow or an unknown one lists them the same way before its usage or refusal.
- **Name**: origin's `owner/name`, or the top-level directory's name when there is no origin.
- **Workflow**: `workflow.rb` in the directory wf is run from, then at the repository's top level, then in each external workflows repository at `<repo>/<owner>/<name>/workflow.rb` (`<repo>/<name>/` with no origin). External repositories are listed in `~/.config/wf/config.toml` (`$XDG_CONFIG_HOME`), which wf reads only for `key = "string"` and `key = ["string", ...]`: `workflow_repos = ["~/dev/client-workflows"]`. The repository's own wins. With none, wf refuses, names every place it looked and points at `wf skill onboard`.
- **State**: `WF_STATE_DIR`; else an existing `.wf/` (in the run directory or at the top level, as this repository has); else `$XDG_STATE_HOME/wf/<owner>/<name>-<8 hex>`, outside the repository, one root per checkout (the hex is from the main checkout's path, so two repositories with one name never share). Every root a run uses is noted under `$XDG_STATE_HOME/wf/projects/`, so `wf inbox` and `wf tui` list waiting runs from every project. Another project's run is shown as `<run>@<project>`, and anything done to it (`wf answer --run`, `wf reply --run`, `wf dismiss`, `wf show`, `wf resume`, and the TUI's actions) goes to that project's root; a resume runs from the directory the run started in.
- **Base**: origin's default branch (`refs/remotes/origin/HEAD`), else the checked-out branch.

A workflow reads its project as `project.name`, `project.base`, `project.checkout` (the main checkout) and `project.dir` (the workflow's own directory), at the top level and in its block; its agents and scripts get `WF_PROJECT`, `WF_BASE_BRANCH`, `WF_CHECKOUT` and `WF_WORKFLOW_DIR`. A script named by an absolute path under `project.dir` is pinned at run start, like `bin/test` in the worktree. `worktree base: project.base` starts each run from the base branch.

A run can take named inputs, read by the workflow as `inputs[:pr]` (strings) and passed to scripts as `inputs` in their JSON. They are recorded on `run.started` (only when there are any) and shown by `wf show`. `worktree base:` can be a callable that works out the base per run, called once at the start with the run's `inputs` and `project`; the ref it returns and the commit it resolved to are recorded on `worktree.created`, so a resumed run starts from the same place. A workflow names the inputs it needs with `workflow :feedback, inputs: [:pr] do`: `wf run` refuses to start it without each one (exit 64, no run), and the TUI's start form shows a field for each above the request. In the TUI's start form, lines `--input name=value` before the request are inputs too. A workflow can say what it does with `description:`, one plain sentence for the owner: `workflow :update, description: "Update a dependency from a PR", inputs: [:pr] do`. It is optional, must be a non-empty string, and is listed by `wf where`, `wf run` (with no workflow or an unknown one) and `wf skill run`; the TUI does not show it. It is part of `workflow.rb`, so, like any edit, adding one changes the trust digest.

A workflow pins the wf it is written for with `wf_version "0.3.0"` (a string literal, at the top level). wf refuses a workflow pinned newer than itself. When the pin is older and some version since then changed what workflows say, `wf run` and `wf where` say so, and `wf migrate` prints a skill for any coding agent: each version's changes since the pin (`skill/wf-migrate/<version>.md`), in order, ending with bumping the pin. `wf migrate <from> [<to>]` names the versions instead. A release that changes what workflows say adds its `<version>.md`.

```ruby
worktree base: ->(run) { `bin/pr-head #{run.inputs.fetch(:pr)}`.strip }
```

```sh
wf run feedback --input pr=123 "address the review on #123"
```

Shared Ruby goes in helpers loaded with `require_relative "<a string literal>"` at the top level. wf reads the workflow and every file it loads before evaluating any of them, the trust digest covers them all, and what runs is the bytes that were hashed (`wf where` and the untrusted refusal list the files). A workflow with no helpers keeps its digest, the sha256 of `workflow.rb`. The TUI's `t` reviews each file.

An agent the mux never sees as an agent (herdr's status stays unknown through start-up) ends the run `agent_unseen` before its first turn, naming it, since wf could not tell when its turns end. A workflow that sets `limits turn_timeout:` (or a step's `turn_timeout:`) runs it anyway. Any agent CLI herdr sees works: `claude`, `codex`, `pi`. tmux sees no agent status at all, so a tmux run never ends `agent_unseen` (see [Multiplexers](#multiplexers)).

wf ships skills for coding agents, kept with wf so they match the installed version. `wf skill onboard` prints the onboarding skill: it has an agent read the project, ask the owner where the workflow should live, how it ships, who reviews and what the owner approves, then write the workflow and its scripts there and check them. `wf skill run` prints how to use wf in the current project (start runs with `--input` and `--background`, answer, resume, clean up), with a live listing of the project's workflows, each with its description and the inputs it declares, read from its trusted `workflow.rb`; with no workflow it says so and points at `wf skill onboard`. Bare `wf skill` prints a short stub that points at the two. `wf skill install` puts the stub, `wf-onboard` and `wf-run` at `~/.claude/skills/<name>/` (`$CLAUDE_CONFIG_DIR`); `wf skill onboard install` and `wf skill run install` install one. An installed `wf-run` is static, so it tells the agent to run `wf skill run` for the project's listing.

Runs share the state directory (`.wf/`, or `WF_STATE_DIR`) and can run side by side: each `wf run` claims a fresh run id and holds `.wf/runs/<run>/lock` (an `flock`) until it ends. A log that says running but whose lock no one holds is `stale`, in every view, and `wf answer` and an agent's `wf post` refuse it.

To give each run its own git worktree (branch `wf/<run>` under `.wf/worktrees/`, shown in herdr as a workspace under the repo's; on tmux every run has its own session anyway), add one line at the top of `workflow.rb`:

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

A second agent can follow the first. Each role runs in its own tab (a window, on tmux), as a fresh process, and both write to the same run log. A later agent's first prompt lists each earlier step's result under `## Earlier steps`, and with a worktree, `$WF_BASE` is the commit the run started from (`git diff $WF_BASE`):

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

A workflow that sets up anything outliving a process (a compose cluster, a database, a server) names a cleanup, one declared script that wf runs once the run is over:

```ruby
script :teardown, run: "bin/teardown"
cleanup :teardown
```

The runner runs it after the last step and before `run.ended`, however the run ends: done, `halt`, blocked, an error (`agent_unseen` included) or Ctrl-C. A run that pauses for `wf daemon stop`, moves to the daemon (`wf detach`, or `Ctrl-\` in its terminal), or is left for recovery (herdr went away, SIGTERM or SIGHUP), has not ended: its cleanup runs when the resumed run ends (in the daemon, for a detached run). It runs in the run's worktree with a script step's JSON on stdin (`step` is `cleanup`) plus `ending`, `{"cause": "done"|"blocked"|"error", "reason": ..., "message": ...}`, and the same environment and pins. It is recorded as `cleanup.started` and `cleanup.ended`, and `wf show` lists it as the last row. A failure is reported and does not change how the run ended. When the runner never ran it, `wf clean` does, before it removes the worktree. A run killed with `kill -9` is stale and plain `wf clean` leaves it alone (it can be resumed); a paused run is left alone even with `--force` (`wf daemon resume <run>` carries it on); `wf clean --force <run>` runs its cleanup, removes the worktree, branch and tabs, and ends it (`error`, reason `abandoned`); a run whose cleanup failed keeps its worktree unless `--force`. It must be safe to run again: a workflow's own steps may have torn down already, and a runner that dies during a cleanup leaves it to be run once more. Its timeout is the run's `turn_timeout` limit (30 minutes under `wf clean`). A cleanup script has no `fallback:`.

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

Without `--run`, `wf answer` answers the one live run waiting on you with an owner step open, bound to your key. With none it refuses; with several it refuses too and prints one ready-to-paste `wf answer --run <run> <exits>` line per run, newest first. Nothing is recorded either way. `wf answer` wraps `Wf::Actions::Answer`, which the TUI uses too, so both apply the same checks.

`wf inbox` lists, newest run first: owner steps waiting for an answer (`waiting`, with the exact `wf answer` command), agents' open questions (`asked`, with the exact `wf reply` command), runs that ended `blocked` (reason and the first line of the last result), and `stale` runs (with the `wf resume <run>` command). Entries are `read-only` when the run is bound to another key. It prints `nothing needs you` and exits 0 when empty.

`wf resume <run>` carries on a stale run (one whose runner died). Run it from the same directory as `wf run`. It takes the run's lock, appends `run.started` with `cause: resume`, and replays the workflow's Ruby with each recorded step answered from the log, never run twice, then goes on live from the open step. The Ruby is the one the run was bound to, under the usual trust check, not whatever `workflow.rb` says now. If it asks for a different step than the log recorded, the run ends `blocked` with reason `diverged`. It refuses a run that is live or ended, an untrusted digest, a missing worktree, a different owner key, and a run that died before its first step. An open script step runs again from the start; an open owner step keeps waiting (answer again if you answered while it was stale); an open `wf ask` is delivered when answered; an agent's open turn is picked up by adopting its tab (or a new tab, with every earlier result, if it is gone). `wf show` says `resumed <n>×` for a resumed run.

`wf detach <run>` moves a run that a terminal holds (its `wf run` or `wf resume`) into the daemon, without ending it; `<run>@<project>` names another project's run. The runner hands the run over at its next safe point: waiting on an agent's turn or on the owner, at once; between steps, at the boundary. A running script is never cut off: `wf detach` says the run is waiting on the script, names the step and returns, and the run moves when the script ends. Otherwise `wf detach` waits up to about 30 s for the daemon to take the run, then prints where it went and how to follow it (`wf show <run>@<project>`, or `wf tui`). Out of time, it says whether the runner has yet to reach a safe point or has let the run go and the daemon is yet to start it. The terminal's runner prints `wf: <run> detached to the daemon; this terminal is free` and exits 0. The daemon carries the run on as `wf resume --background` would: the agent's open turn in the same tab, the open owner step or question waited on again. `wf show` says `detached: <when> to the daemon (via wf detach)`, from the log's `run.detached`, and a detach is not counted as a resume. `wf detach` refuses, and leaves the run alone, when the run has ended, is stale (`wf resume <run> --background`), is paused, or is already in the daemon; when its runner is on another host, another user's, or from a wf before detach; and when the daemon is not running or is stopping. The run's own state is reported first. If the daemon can't take the run during the handover, the terminal's runner keeps it and says `wf: the daemon could not take <run> (<error>); <run> stays in this terminal`.

A detached run doesn't keep its terminal's environment. Script steps and agent tabs that start after the move get only the daemon's, plus the terminal's `PATH`, state and config directories, and herdr and tmux settings. So a script or agent that needs `SSH_AUTH_SOCK` or an API key exported in the terminal may not find it, as with `wf resume --background`.

`CLAUDE_CONFIG_DIR` always goes to every agent. Any other variable every agent needs is added to that whitelist in `~/.config/wf/config.toml` (`$XDG_CONFIG_HOME`):

```toml
[agents]
env = ["EXAMPLE_*", "EXAMPLE_HOME"]
```

Each entry is a variable's name, matched case and all, and may have `*`, which matches any run of characters, none included: `EXAMPLE_*` is every variable that starts `EXAMPLE_`, `*_TOKEN` every one that ends `_TOKEN`. An entry is letters, digits, `_` and `*`, not starting with a digit; one of stars alone (`*`) would pass everything, so wf refuses it, and anything else that is not a name, by line. A variable set to the empty string counts as set. The variables that say which multiplexer and pane you are in, `TMUX`, `TMUX_PANE`, `TMUX_TMPDIR` and every `HERDR_*`, and wf's own, every `WF_*`, `PATH` and every `XDG_*`, are wf's to set and are never passed this way, even when an entry names or matches them. Without `[agents]`, or with `env = []`, the whitelist is `CLAUDE_CONFIG_DIR` alone; naming it too changes nothing. Each agent launch passes the whitelisted variables from the runner's environment explicitly, so the multiplexer's own environment (a tmux server keeps whatever it started with) can't drop or replace them; a variable the runner doesn't have is still left to the multiplexer. They go to the multiplexer as command-line arguments (tmux `new-window -e`, herdr `--env`), so while that command runs other users on the machine can briefly see their values in the process list: wf assumes a machine you alone use. A run the TUI starts or resumes in a tab carries the TUI's whitelisted variables to it the same way. The daemon records these variables' values as it starts (`agent-env.json` beside `daemon.json`, readable only by you), and `wf daemon start`, `wf daemon restart` and `wf daemon run` (in the foreground) start the next daemon with them over the shell's environment, those the whitelist still matches, so a shell without `CLAUDE_CONFIG_DIR` doesn't log agents out; `--fresh-env` takes the shell's. While the config can't be read, the last daemon's whitelist stands in for it. Each recorded value kept over another in the shell is named, never its value (`wf: kept the last daemon's CLAUDE_CONFIG_DIR (this shell's differs; --fresh-env takes it)`). `wf daemon start` and `restart` also name each one the new daemon has otherwise than the last daemon's (`wf: the new daemon's CLAUDE_CONFIG_DIR is unset (was set); agents will use ~/.claude`), or, with no record of the last, a new daemon without `CLAUDE_CONFIG_DIR` (`wf: the new daemon's CLAUDE_CONFIG_DIR is unset; agents will use ~/.claude`), and `wf daemon status` lists them, with only `CLAUDE_CONFIG_DIR`'s value; an entry that can name only variables wf reserves (`TMUX`, `WF_*`) shows as `reserved`. Under `wf daemon install`'s unit the daemon has the unit's values, which `wf daemon install` sets again by the same rule, the last daemon's record over your shell's; `wf daemon install --fresh-env` takes your shell's alone. There `wf daemon start --fresh-env` and `restart --fresh-env` change nothing, and say so (`wf: --fresh-env changes nothing under the daemon's unit; wf daemon install --fresh-env gives it this shell's agent variables`).

A run started in a terminal says how: `wf: r-c41a started (fix); wf detach r-c41a or Ctrl-\ moves it to the daemon`. A terminal `wf resume` ends its resumed line with the same hint (`wf: run r-c41a resumed: workflow fix, 3 steps from the log; wf detach r-c41a or Ctrl-\ moves it to the daemon`); a run the daemon started has none. `Ctrl-\` in the run's own terminal (SIGQUIT; no raw mode) detaches it as `wf detach` does, at the same safe points, and the terminal prints `wf: r-c41a detached to the daemon; this terminal is free`. Pressed while a script runs, the terminal says `wf: r-c41a is running a script (<step>: <command>); it moves to the daemon when the script ends`. When the daemon is not running or is stopping, the terminal prints `wf detach`'s refusal line and the run goes on there. `wf show` says `(via Ctrl-\)`. Ctrl-C still ends the run (`interrupted`). Pressed while the run is being handed over, the handover finishes first: the terminal says `wf: waiting for the daemon to answer about r-c41a; then r-c41a ends or stays in the daemon`, and if the daemon takes the run, it goes on there; if not, the terminal takes it back and ends it. Only a runner whose stdin is a terminal traps `Ctrl-\`, and for any other the hint leaves the key out (`wf detach r-c41a moves it to the daemon`); a run the daemon started keeps SIGQUIT's default, and the agents and scripts of a daemon run start their own `wf run`s as terminal runs.

Once you have dealt with a blocked run (delivered it by hand, say), `wf dismiss <run> [text]` takes it out of `wf inbox` and the TUI with an owner-signed `run.dismissed`. The log still says why the run blocked; `wf show` adds a `dismissed:` line with the note. It refuses a run that is not `blocked`, one already dismissed, and one with no owner key bound.

On a bounce, the next prompt lists the owner's text under `## Earlier steps`.

In a workflow with `human :owner`, an agent can also ask you something without ending its step. The turn prompt offers it:

```sh
wf ask "Use tabs or spaces?"          # (agent) records the question and returns at once
wf reply --run <id> "Spaces."         # (owner) signed, like wf answer
```

`wf ask` appends one `question.asked` and prints its event id. The agent may stop and wait, or keep working: while the question is open, its going idle is not a missing result, so the runner waits (no reminder, and no `turn_timeout` until the answer is delivered). Once you reply and the agent is idle, the runner types your answer into its tab (`## The owner's answer`, the question, your text, and the finish commands again), records `question.delivered`, and the turn goes on. `wf show` and `wf status` print the open question (`asked:    dev: Use tabs or spaces? (#9)`, then `answered, not yet delivered` or `delivered`).

When the answer is a choice, the agent can offer 2 to 4 options with `--option` (the turn prompt tells it to, with its recommendation first, and that you can always answer outside them), each `"<label>[: <description>]"` (the text before the first `: ` is the label):

```sh
wf ask "Tabs or spaces for the config file?" \
  --option "Spaces: matches the rest of the repo" \
  --option "Tabs: matches .editorconfig"
```

`--option` can come anywhere in the arguments, before, after or among the question's words, which are the rest in order. `--` ends the flags: everything after it is the question, so a question can say `--option` itself (`wf ask --option A --option B -- "Should I add --option C?"`). `wf inbox`, `wf show` and the TUI's run view number the options under the question (`1. Spaces — matches the rest of the repo`). `wf ask` refuses, with exit 66 and nothing recorded, a single option, more than 4, an empty label, a label over 40 characters or only digits, two labels that differ only in case, a newline in a label or description, and the label `other`, which is reserved for answering outside the options. A question without options looks as it always has.

You answer a question with options by picking one, by number (from 1) or by its full label, ignoring case, with an optional note:

```sh
wf reply --run <id> --pick 2                            # Tabs
wf reply --run <id> --pick tabs "and fix .editorconfig"
wf reply --run <id> "Neither: this file is generated"   # an answer outside the options
```

`--run` and `--pick` come before the note, in either order. The answer records the option's label (`question.answered`'s `pick`), and the agent's next message opens with `picked: Tabs`, then `The owner picked option 2: Tabs (matches .editorconfig).` and your note. A plain reply to a question with options is an answer outside them: the agent's next message opens with `picked: other`, then `The owner chose none of your options. Their answer:` and your text, and tells it to reconsider how it framed the question before it carries on, asking again with `wf ask` if it still needs a decision. `wf show` and the TUI's run view add `picked: Tabs` to the question row (`picked: other` after a plain reply), as does `wf status`'s `asked:` line. For such a question `wf inbox` shows both commands (`reply: wf reply --run <id> --pick <n> ["<note>"]`, then `or: wf reply --run <id> "<text>"`). Refused with nothing recorded: `--pick` on a question without options (exit 67), `--pick other` (a plain `wf reply` is how you answer otherwise), and a number or label that matches no option, which lists them (exit 66).

A question belongs to the step it was asked in: if the agent reports first, or the run ends, it closes and a late `wf reply` is refused. A run has at most one open question. `wf ask` is refused outside a turn, from a role other than the turn's, in a run that is not live, from a script step (a script exits 2 to escalate instead), and in a run with no owner. Without `--run`, `wf reply` answers the one live run whose open question is bound to your key; with none or several it refuses, listing one `wf reply --run <run> "<text>"` line per run (for a question with options, its `--pick` line with the plain one under it). `wf reply` wraps `Wf::Actions::Reply`, which the TUI uses too.

## Inbox hooks

An inbox hook sends an agent's open question (an `asked` entry), and a step waiting for you (a `waiting` entry) if you turn that on, to a service you already use, such as GitHub Issues or Fizzy, so you can answer it from there. Each hook is a table in `~/.config/wf/config.toml` (`$XDG_CONFIG_HOME`):

```toml
[hooks.github]
adapter = "wf-hook-github"      # a command: on PATH first, then wf's own adapters/
whitelist = ["octocat"]         # the remote identities whose answers count
sends = ["questions", "steps"]  # what it sends; only questions when left out
default_repo = "example/inbox"  # everything else is the adapter's own settings

[hooks.github.repos]
"acme/storefront" = "example/inbox"
```

`adapter` and a non-empty `whitelist` are required. `sends` lists what the hook sends: `questions` (agents' questions), `steps` (owner steps; see [Forwarding steps](#forwarding-steps)) and `trust` (see [Trust requests](#trust-requests)). Every other key, and each sub-table (one level, whose keys may be quoted), goes to the adapter as it is. A hook covers every project on the machine. wf refuses a malformed table, naming its line, as it does anything else in the file it does not read.

`wf hooks` lists each hook, its adapter, where the adapter was found (an absolute path, the first on `PATH`, or wf's bundled `adapters/`; your own copy on `PATH` wins) and how the hook is doing (see [When a hook fails](#when-a-hook-fails)):

```
$ wf hooks
github  wf-hook-github  ~/.local/bin/wf-hook-github  ok  2 open, last poll 12s ago
fizzy   wf-hook-fizzy   adapter not found on PATH    never polled
```

An adapter is any executable that speaks the protocol in [`adapters/PROTOCOL.md`](adapters/PROTOCOL.md): one process per call, one JSON object in and one out, with the verbs `forward`, `poll` and `close` (and `add` at version 2).

### Forwarding questions

`wf hooks poll` runs one pass of every hook and exits. Each agent's open question in a live run bound to your owner key, in any project on this machine, goes to each hook once (`forward`), keyed `<run>:<seq>@<project>`. Blocked, stale or paused runs stay local, as do owner steps unless the hook sends them. It needs your owner key (`wf owner init`) and prints a line per hook:

```
$ wf hooks poll
github  forwarded 1, answered 2, held 1, closed 1; not forwarded: no repo for acme/storefront
fizzy   failing: exit 1: fizzy: not authenticated
```

`forwarded` always shows; `answered` (answers recorded in this pass), `held` (answers newly held in it) and `closed` (items closed) only above 0; the sections below say what they are.

It exits 1 when any hook failed: its adapter was not found, exited non-zero (wf shows its stderr's last line), printed something other than one JSON object, or gave no result within 60 seconds. A failing hook is tried again on the next pass. One failed call does not hold up the pass's other questions, answers and closes.

A question the adapter refuses (it answers `{error}`, such as for a project with no repository) is only not forwarded: the hook is not failing, the line says why after `not forwarded:` (each reason once), and the exit status is 0. Every pass tries that question again, and it does not hold up the others.

Which question went to which remote item is kept per hook in `~/.local/state/wf/hooks/<name>.json` (`$XDG_STATE_HOME`), with the hook's last poll, its error while failing, and why any question was not forwarded (`not_forwarded`, cleared once the question forwards or ends). Steps are kept the same way. It is bookkeeping, not history: `rm -r ~/.local/state/wf/hooks` forgets it, and the next pass finds the existing items again through the key each adapter embeds in them.

### Forwarding steps

A hook whose `sends` has `steps` also sends each step of your own (`by: :owner`) that a live run is waiting at, through the same passes. Every such step goes out, from every project; no workflow has to change. The item shows the step's question, with the results its `shows:` names, then the run's request and the latest step's report, then the step's exits, one comment each. A result is there in full, going on in comments if need be, where `wf inbox` shows a long one's opening. The question, the results, the request and the report are posted as code, exactly as they were written, so nothing in them can hide or pass for wf's own lines. A very long line runs off the right edge of its block, so scroll sideways before you approve:

- **Answer:** 👍 an exit. It answers the step as `wf answer` would, `via github (octocat)` in `wf show`. To add a note, comment first, then 👍 the exit.
- A comment alone answers nothing, nor does a 👍 on your own comment: a step has to end in one of its exits.

An item is for one visit to the step. When the run comes back to it, that's a new item, and a late 👍 on the old one answers nothing. A run that's paused or stale holds the answer, as below. A step too long for the service, or with a result wf can't read in full, goes out without its exits, with the `wf answer` command to answer it in wf.

**When an item is no longer what wf posted.** On GitHub and Fizzy others can edit wf's posts: a comment `1. approve` made to say `2. changes` would have your 👍 answer the opposite of what you read. So as wf reads a 👍, each of its posts on the item (the item itself, its further parts, its exits) must still read as it was sent. If one was edited or deleted, or on GitHub hidden, the 👍 answers nothing: the item closes, saying so (`Edited: a post here was changed or deleted after wf sent it. Nothing was answered. A new one follows.`), and the next pass sends a new one for the same visit. A held answer is dropped the same way. Other people's comments may be edited freely. An edit put back still counts on GitHub; Fizzy doesn't say when a post was edited, so there **an edit put back before wf looks doesn't show**. wf sends at most 3 new items for a visit. After that `wf hooks` says `not forwarded: its posts were changed 4 times; answer it in wf`, and you answer it there. An answer in wf always counts, whatever was edited.

A hook whose adapter can't say what its posts read (one of your own that predates this) is sent the step, but no 👍 counts: `not forwarded: the adapter doesn't say what its posts read`.

Before you turn it on:

- **The whitelist is the only safeguard.** Anyone holding a login on it can pass your gates from anywhere, and an agent that can reach such a login (the same `gh` login, say) can pass its own.
- **What's posted can be read by whoever reads the tracker or board:** each run's request and its steps' reports, with any secrets in them, and the emails the service sends about them can't be taken back.

### Answering from the service

The same pass then polls each hook for what people said on the forwarded questions (`poll`). Only the identities on the hook's `whitelist` count, compared ignoring the case of ASCII letters. The 👍 is the send button:

- **Pick an option:** 👍 its comment. To add a note, comment first, then 👍 the option; a comment made after the 👍 is not part of the answer.
- **Answer in your own words:** comment, then 👍 your own comment. On a question with options, the agent hears that you chose none of them.
- **A question without options:** a comment answers by itself. (With options, a comment answers nothing until you 👍.)

The first completed answer wins. wf records it as if you had typed `wf reply`, signed with your owner key, with the hook, the remote author and the item's URL (`via github (octocat)` in `wf show`). An answer to a run that is stale or paused is held, and recorded by the first pass after the run is live again if its question is still open. Until then you can change your mind: your newest 👍 becomes the held answer, though nobody else's does; on a question without options a later comment alone changes nothing, so 👍 it, or delete the first one; take back all of yours and it is withdrawn, the earliest left taking its place; an answer from someone taken off the whitelist is dropped. Once recorded, the first answer stands.

Replies that do not count (from someone not on the whitelist, or after an answer) are noted in the hook's state file, under `ignored`, the last 20 with the reason.

### Closing the remote item

Last, the pass closes the item of each question that has ended, with a comment saying how (`close`): answered through a hook, answered in wf (`wf reply` or the TUI), or unanswered because its step or its run ended. For an answer given in wf the comment is only `Answered in wf.`: what you typed stays on your machine. A closed item is not polled again, so later replies to it are ignored.

A stale or paused run's question has not ended: its item stays open, and an answer held for it waits. If the question ends first, the item is closed as above, and the held answer is dropped and noted under `ignored`. An item that cannot be closed makes the hook failing, and the next pass tries it again. An item that could only be posted in part takes no answers until a later pass completes it, and is closed the same way if none does; its adapter has to say which item it left, as wf's own do.

If you delete an item on the service and the adapter can tell, wf stops tracking it: the hook's other questions carry on, the question stays open in wf and is not forwarded again, and `wf hooks` and the TUI note it once (`r-3f2a@acme/storefront: remote item deleted; no longer tracked`). An answer already held on it is still recorded. The GitHub adapter can tell (from an issue's 410 Gone, in a repository whose issues are on). The Fizzy adapter takes a card that isn't found for deleted while your login can still see the hook's board, as Fizzy says the same of a deleted card and of one your login can't see.

### Trust requests

With `trust` in a hook's `sends`, and an owner key, a run that `wf run` refuses because its workflow isn't trusted isn't forgotten: wf keeps it, with its request and inputs, until the workflow is trusted. The command still exits 1, and says so:

```
$ wf run fix "add a copy-to-clipboard button"
wf: workflow.rb is not trusted (sha256 4be1…). Review it, then run: wf trust 4be1…
wf: or approve it in github, where a request is on its way. Either way, this run then starts by itself in the background
```

Runs refused for the same code in one project wait together, at most 10 per project, for 7 days. The same run (its workflow, request, inputs and directory) waits once, and one that was declined isn't asked about again for 7 days, in any worktree or clone of the project, unless the code changes. A request and inputs over 20,000 characters aren't kept, nor a workflow over 256 KB, which couldn't run. A refused `wf resume` isn't either, nor a run the TUI's form turns away.

The next pass sends each request through every hook with `trust` in its `sends`, as one item: the runs that wait on it, and the workflow in full, or what changed since the version the project last ran that you still trust. A run refused for the same code later is added to the item as a comment. A workflow too long for the service goes out without its code, to be trusted in wf. Trusting the workflow in wf closes the item, saying which runs started; so does the end of its 7 days, or the runs' directories being gone. If you delete the item on the service, it isn't sent again until a run is refused for that code again.

`wf hooks` lists the first three runs that wait, under each such hook:

```
  waiting for trust: fix "rename the export menu" (acme/storefront), 2h ago
```

Should the file wf keeps them in be damaged, the next change sets a copy aside, and `wf hooks` says so until you delete it: `wf: ~/.local/state/wf/waiting/requests.json.damaged-20261211T090000Z is damaged, so the runs it kept wait no more; delete it once you have looked`.

The bundled [GitHub](#github-issues) and [Fizzy](#fizzy) adapters both send them.

**Approving it.** A 👍 on the comment headed `React here`, from someone on the hook's `whitelist`, trusts the workflow as it was shown and starts every run that waits for it, in the background; the item then closes, saying which started. For one that didn't it posts wf's own reason, such as `no workflow :fxi`, and never a path on your machine or what the run printed: those are in `wf hooks poll`'s line or the daemon's log, after the counts, otherwise `its reason stays on the machine, in wf's output`. Nothing else on the item counts: no comment, and no reaction to anything else. The first 👍 or 👎 there counts, and none once the item is closed on the service. Runs of the same code in other projects start too, and their items close as approved on another project's request. An approval with no daemon running is held, as an answer is, and follows its giver's latest choice until the daemon is back; what's started gets the daemon's environment.

**Declining it.** A 👎 there declines the runs that wait on it, in that project only: they never start by themselves, and the same run isn't asked about again for 7 days unless the workflow changes. To run one all the same, trust the workflow in wf and type it again.

**When it's no longer what you read.** A 👍 trusts nothing when one of wf's posts on the item was edited or deleted since, or when the workflow in the runs' directories isn't the code shown any more. The item then closes, saying so, and a new one asks about the same runs with the code there is now, for 7 days of its own. (If only some of the directories changed, the runs of the others start.) The same goes for runs waiting in a directory where a run is refused at newer code. Once you trust that newer code in wf, the old item closes, and nothing starts: run it again. An edit to the workflow alone sends nothing and closes nothing.

**At most 10 a day.** wf sends at most 10 trust requests for a project in any 24 hours, going by the project's name, however they ended and whichever clone or worktree they came from, so nothing can flood your tracker. After that a refused run isn't kept, unless it joins a request that's out already:

```
wf: 10 trust requests were sent for this project in the last day, so this run is not sent. Trust the workflow, then run it again
```

A run kept before that, whose request hadn't gone out yet, waits its turn (`wf hooks` says `not forwarded: ... (10 trust requests were sent for this project in the last day)`), and a 👍 that would ask again does nothing until there's room.

Before you turn it on:

- **A 👍 from a whitelisted login runs code on your machine, as you.** The whitelist is the only safeguard: wf checks only the login the service reports. Anyone who holds one, from anywhere, can get code onto the machine: with a stolen token, a lost phone, an agent in a sandbox that has the login but not the machine, or whoever runs the service.
- **An agent can approve itself.** One that runs as you, with a whitelisted login within reach (the same `gh` login, say), can ask wf to run a workflow it just edited and 👍 its own request.
- **A 👍 can start more than its giver read.** A run added a moment before or after it starts with the others, and so do runs waiting on the same code in another project.
- **A very long line runs off the right edge** of the code it's in. What's out of view runs as well, so scroll sideways before a 👍.
- **A published Fizzy board is on the web.** wf checks whether a GitHub repository is public, but not whether a Fizzy board is published: anyone with the board's link reads the workflow's code and every run's request and inputs. Send trust requests only to a board that isn't published.
- **Trust doesn't expire and isn't per project.** Approved code is trusted for every project from then on, and wf has no command to take that back. The scripts and prompt files a workflow uses aren't covered.

Whoever can read the tracker or board can read what's posted there: the workflow's source with its prompts, and each run's request and inputs, with any secrets in them, also in the emails the service sends.

Trusting the workflow starts the runs that wait for it, in every project, in the background:

```
$ wf trust 4be1…
wf: trusted 4be1…
wf: r-3f2a started in the daemon (acme/storefront, fix)
wf: follow it with: wf show r-3f2a@acme/storefront, or wf tui
```

Each starts once, with the request and inputs it was asked with, in the directory it was asked from, as that is now. It gets the environment `wf trust` (or `wf tui`) was typed in, as with `wf run --background`. One whose workflow has changed again since it was refused doesn't start: only the code you trusted runs, and wf checks that again as the run starts. Nor does one whose directory is another project's by now. `wf trust` says why a run didn't start, and it isn't tried again: run it yourself. Typing a waiting run yourself once its workflow is trusted takes it off the list.

Typed again while the run that trusting started is still live, the same run is turned away, once:

```
wf: this run already started when the workflow was trusted: r-3f2a. Run the same command once more to start another
```

A run's log says which waiting run it was started for, so one that started isn't started again should `~/.local/state/wf` be restored from a backup. A daemon older than your `wf` starts none of them: `wf trust` then says `wf: 1 waiting run starts once the daemon is restarted, as it is an older wf (wf daemon restart)`.

Without a daemon the runs go on waiting. The daemon starts what was trusted meanwhile, when it comes up and about every 30 seconds, with its own environment, and says so in its log. A run wf was starting as it was killed isn't started again, since it may have started. wf looks for it; if it isn't there, it says `may have started`, as it does when the daemon didn't answer: look in `wf tui` before you run it again.

What waits is in `~/.local/state/wf/waiting/` (`$XDG_STATE_HOME`), which only you can read: the requests, with the runs' inputs as you typed them, and the code each was refused for. `rm -r` it to forget them all.

### GitHub Issues

`adapter = "wf-hook-github"` (bundled, in `adapters/github-issues/`) talks to GitHub through the `gh` CLI and its login, so `gh auth status` must succeed for the user wf runs as. Its settings are `repos`, a sub-table mapping each project to the `owner/repo` its questions and steps go to, and an optional `default_repo` for every other project. Without `default_repo`, a question from an unmapped project is not forwarded and the hook reports `no repo for <project>`.

Each question opens one issue in its project's repository, labelled `wf` and `wf:<project>` (the labels are created when missing). The title is the question's first line, cut at 80 characters; the body has the question in full, `run <run> · <project> · <step> · <role>`, how to answer, and a hidden `<!-- wf:key <key> -->` that lets a later forward find the issue instead of opening another. A question with options gets one comment per option (`1. Spaces — matches the rest of the repo`), each with a hidden `<!-- wf:option N -->`. Each poll reads every comment on the issue and every 👍 on those comments, by anyone, with its time; wf, not the adapter, applies the whitelist and decides which of them answer. When the question ends, wf comments how (marked `<!-- wf:closed -->`) and closes the issue. A marker counts only as the last line of something the adapter's own GitHub account posted, so nobody else's comment or issue passes for wf's; that account may be your own. Text too long for GitHub is cut, ending in `…`, and so is a label over 50 characters. What's posted goes to `gh` on its standard input, so other users' process lists don't show it.

An owner step opens an issue the same way, with one comment per exit (`1. approve`) and all of its text: what doesn't fit the issue goes on in comments after it (marked `<!-- wf:part N -->`), ahead of the exits. The question, the results, the run's request and the report are shown as code, and only wf's own lines are Markdown. Each poll also reads what wf's posts on it say now, with when GitHub says each was last edited or that its title was changed, so an edit put back still shows; a comment that was deleted or is hidden counts as gone. (A comment hidden and shown again before wf looks doesn't show.) A step that doesn't read as it was sent while wf is still posting it stays `not forwarded`.

A trust request goes the same way, all of it, and its last comment is the one to react to, headed `React here` (marked `<!-- wf:react -->`); a run refused later is a comment of its own (`<!-- wf:added ... -->`). Each poll also reads the 👎s on that comment, and what each of wf's posts on the issue says now, with when GitHub says it was last edited or that its title was: an edit put back still shows, and a comment that was deleted or is hidden counts as gone. (A comment hidden and shown again before wf looks doesn't show.) A request that doesn't read as it was sent while wf is still posting it stays `not forwarded`.

A trust request goes to a public repository only with `public_trust = "yes"` in the hook's table. Without it, `wf hooks` says `not forwarded: example/inbox is public; trust requests go there only with public_trust = "yes"`. wf asks GitHub each time it posts one, so a repository made public later is noticed; what was already posted there stays. Questions and steps aren't held back.

### Fizzy

`wf-hook-fizzy`, bundled, puts each question on one card on a Fizzy board, through the [`fizzy` CLI](https://github.com/basecamp/fizzy-cli) and its login (`fizzy auth status`):

```toml
[hooks.fizzy]
adapter = "wf-hook-fizzy"
whitelist = ["owner@example.com"]  # Fizzy users' email addresses
board = "Inbox"                    # a board's name or id (required)
column = "Asked"                   # a column on it, name or id (optional)
```

The card says what a GitHub issue says, in the same words: the question, its run, project, step and role, and how to answer; each option is a comment below it. An unknown board or column is the hook's error, and nothing is created. wf's markers are visible, as short code lines: `wf:key <key>` on the card, `wf:option N` on an option's comment, `wf:closed` on the comment wf leaves when the question ends, when it also closes the card. A later forward that finds the card puts back any option comment that was deleted. A step is a card too, with a comment for each of its exits. Its question, results, request and report are code blocks, shown exactly: lines, spaces and blank lines as they are, with nothing in them a link, a mention or markup. A long line scrolls sideways. What's posted goes to `fizzy` on its standard input, not its command line. What doesn't fit the card goes on in comments marked `wf:part N`, above the exits. For a step, a poll also reads what each of wf's posts on the card says now, styles included, since a style can hide text; a new title, a picture or a to-do list on the card is an edit of it, while moving, closing or postponing it isn't. A step that doesn't read as it was sent while wf is still posting it stays `not forwarded`. Each poll reads every comment on the card and every 👍 on those comments, by anyone. A 👍 is a reaction of 👍 (any skin tone), `+1` or `:+1:`; other reactions are not answers. Fizzy does not say when a reaction was given, so a 👍 counts from the poll that first sees it. `rake smoke:hooks` with `WF_SMOKE_FIZZY_BOARD` set to a throwaway board tries the adapter against real Fizzy, and `WF_SMOKE_WAIT=<seconds>` waits for you to 👍 an option there.

A trust request is a card as well, all of it, and its last comment is the one to react to, headed `React here` (marked `wf:react`); a run refused later is a comment of its own (`wf:added ...`). On that comment a 👎 (any skin tone, `-1` or `:-1:`) counts too. Each poll also reads what each of wf's posts on the card says now, styles included, since a style can hide text. A comment that was deleted counts as gone. So does one posted again in its place. A new title, a picture or a to-do list on the card is an edit of it; moving, closing or postponing it isn't. Fizzy doesn't say when a post was last edited, so **an edit put back before wf looks doesn't show**, except of the title. A request that doesn't read as it was sent while wf is still posting it stays `not forwarded`. **wf doesn't check whether the board is published to the web**: if it is, anyone with its link can read the request, with the workflow's code and the runs' requests and inputs. Use a board that isn't published.

### In the daemon

While the wf daemon runs, it runs the same pass of each hook about every 30 seconds, so nobody needs to run `wf hooks poll`. Each hook has a thread of its own: a slow service holds up neither the daemon nor the other hooks. After a failure the next try is 60, 120, 240, then 300 seconds later; one pass that succeeds returns to 30. A question that is not forwarded is not a failure. The daemon's log (`wf daemon run`'s stderr) says what happened, in `wf hooks poll`'s words, and nothing for a pass with nothing to do:

```
wf: hooks: github forwarded 1, answered 1, closed 1
wf: hooks: github not forwarded: no repo for acme/storefront
wf: hooks: fizzy failing: exit 1: fizzy: not authenticated (next try in 60s)
wf: hooks: fizzy ok again
```

Hooks run by the daemon use the logins `gh` and `fizzy` have stored. The daemon's systemd unit carries no tokens such as `GH_TOKEN` from your shell. It does carry the agent whitelist's variables, `CLAUDE_CONFIG_DIR` and those `[agents] env` names, with their values taken as `wf daemon start` and `restart` take them: the last daemon's record over the environment of the shell that ran `wf daemon install` (the unit file is readable by you alone), `--fresh-env` taking your shell's alone. Install prints their names, never their values: which came from your shell, which from the record, on stderr each recorded value kept over a different one in your shell (`wf: kept the last daemon's CLAUDE_CONFIG_DIR (this shell's differs; --fresh-env takes it)`), and which the unit leaves unset (`wf: the unit leaves CLAUDE_CONFIG_DIR unset; agents will use ~/.claude`). Running it again updates them. The unit is written to a new private file and renamed into place, so one left readable by others by an older wf never holds the values; a unit that is a symlink stays one, and the file it points to is the one replaced.

The daemon reads the config again before each pass, so a change needs no restart: somebody taken off a `whitelist` counts no more from the hook's next pass, a hook you take out stops, and one you add starts within about 30 seconds. While the config can't be read no hook passes, so nothing is accepted by settings you may have changed: the log says so once (`wf: hooks: no pass until the config is fixed: ...`), `wf hooks` fails with the error, and `wf daemon status` says `config error`. Your owner key is read once, so run `wf daemon restart` after replacing it. A `wf hooks poll` run meanwhile takes turns with the daemon's pass of the same hook. A stopping daemon gives a pass under way 5 seconds to finish, then ends its adapter.

### When a hook fails

A hook is failing when its last pass could not run: the adapter was not found, crashed, timed out or printed something wf could not read, or refused a `poll` or `close`. `wf hooks` says since when and why, and exits 1 while any hook is failing:

```
$ wf hooks
github  wf-hook-github  ~/.local/bin/wf-hook-github  ok  2 open, 1 held, last poll 12s ago
  ignored: octocat on r-3f2a@acme/storefront (not on the whitelist), 4m ago
  not forwarded: r-9b1c@example/app (no repo for example/app)
fizzy   wf-hook-fizzy   ~/.local/bin/wf-hook-fizzy   failing since 10:42: exit 1: fizzy: not authenticated
```

A hook that is not failing is `ok`, with its open remote items, those holding an answer for a run that isn't live (`held`), and its last poll, or `never polled`. Under it are the last three replies wf ignored and the first three questions the adapter refused; a refused question leaves the hook `ok` and the exit status 0. `wf daemon status` sums it up in one line after the multiplexers', `hooks     github ok, fizzy failing since 10:42` (`none` without hooks). Both read the hooks' state files, so they work whether or not the daemon is running.

## wf tui

`wf tui` is where you work with wf: what needs you, live, and the answers to it. Run it in any terminal (a herdr tab of its own works well), in the directory you start runs from or with `WF_STATE_DIR` set:

```sh
wf owner init      # once; wf tui refuses with exit 64 without a key
wf tui
```

The top line shows `owner <key_id>`, the state directory and `live <n>`. When wf's own code is newer than the running TUI it says `wf changed on disk; R restarts`; `R` reruns `wf tui` in the same tab on the new code. When `workflow.rb` is not trusted it says `workflow.rb not trusted; t reviews`; `t` opens the digest, the commit that last changed the file and any uncommitted diff in a pager, and `t` there trusts it (as `wf trust <digest>` does). With [runs waiting](#trust-requests) for that code, the pager starts with `trusting this starts 2 waiting runs`, and once they're started, in the background, the bottom line says how it went: `trusted; started r-3f2a`, `trusted; started 2 runs`, `trusted; started 1 of 2 runs: <the first reason>`, or without a daemon `trusted; 2 runs start once the daemon runs`. Quitting (or `R`) waits until they are started, and if the bottom line had yet to say how it went, the terminal then does, in the words `wf trust` prints. Ctrl-C ends that wait. While an [inbox hook](#inbox-hooks) fails it says `hook fizzy failing: wf hooks` (or `2 hooks failing: wf hooks`), and a reply a hook ignores while the TUI is open shows once on the bottom line, `ignored: mallory on r-3f2a (not on the whitelist)`, the run named as in the inbox (`r-3f2a@beta` for another project's). The inbox below is `wf inbox`, re-read every second.

Select a `waiting` entry you own and press Enter to answer: the form shows the question, the exits and a text box. Tab picks the exit, Ctrl-S submits through `Wf::Actions::Answer`, Esc cancels, and Ctrl-O reads a long question in full. A form answers only what it showed when it opened: if that was answered elsewhere meanwhile, the submit is refused and recorded nowhere, even when the run is waiting on you again; your text stays in the form until Esc, and the next answer or reply form on that run offers it back with Ctrl-R (`[ctrl-r bring back draft]`), to edit or clear; without Ctrl-R it is never sent, and it is gone when the TUI quits or restarts. An `asked` entry opens the reply form the same way. When the agent offered options, the entry counts them (`(2 options)`) and the form lists them under the question, with a picker labelled `pick:` whose last choice is **other**. The first option is picked when the form opens, so Ctrl-S answers with it at once; Tab, ← and → (or a tap) pick another, and the text is an optional note (`note (optional)`). With **other** picked the text is your answer outside the options (`your answer`), and the form refuses it empty. A pick goes through `Wf::Actions::Reply` as `wf reply --pick` does. Enter on a `blocked` entry opens its blocked text in the pager; on a `stale` entry it offers `y` to run `wf resume <run>` in its own herdr tab (a tmux window when the TUI runs inside tmux). Without either, the TUI prints the shell command instead.

`v` opens a run view: `wf show`'s screen, polled live. Enter on a step row opens its result in a pager, and `a` answers or replies. `r` lists every run, newest first.

A live run whose runner is a terminal's, not the daemon's, is tagged `[in a terminal]` on the runs list, in the run view's header, and on its `waiting` or `asked` inbox entry. `D` on it asks `detach <run> to the daemon? (y/n)`, and `y` runs `wf detach <run>` (waiting for it, up to about 30 s): its line, or why not, is the notice, and the tag is gone on the next poll. Runs in the daemon, and untagged runs, don't offer `D`.

`d` on a `blocked` entry (or its run view) opens the dismiss form (`Wf::Actions::Dismiss`, same checks as `wf dismiss`). `c` on the runs list or run view cleans that run as `wf clean` would, never with `--force`.

`n` starts a run: pick a workflow `workflow.rb` defines (an untrusted file refuses the form), type the request, and Ctrl-S runs `wf run <workflow> '<request>'` in its own herdr tab (a tmux window when the TUI runs inside tmux), which stays open after the command exits. The run keeps going after the TUI quits. Without either, the form gives the command to paste. While the daemon runs, `n` and `y` go to it instead, and no tab or window opens.

Under herdr, each new `waiting`, `asked` or `blocked` entry pops a notification (once per run, kind and step; entries present at startup do not notify). On the run view, `g` focuses the selected step's agent tab.

Inside tmux (`$TMUX` set), the TUI's own multiplexer is the tmux it runs in, on `$TMUX`'s server; outside tmux it is herdr. Inside tmux:
- A notification is a one-line tmux message, shown for 5 seconds on every client attached to the TUI's server. With no client attached, nothing shows.
- `n` and `y` open `wf run` or `wf resume` in a new window of the TUI's own session, without switching to it: `started wf run fix in window @12`, `resuming r-c41a in window @12`. The run itself then opens its own session (on tmux) or tabs (on herdr), as its workflow says.
- `g` follows the run's own multiplexer and server, not the TUI's. For a tmux run on the TUI's server it switches your client to the agent's window (a window id selects its session too). Outside tmux, or for a run on another tmux server (`socket:`), it shows the command that attaches to the window instead: `tmux attach -t @3`, or `tmux -L agents attach -t @3`. A window that is gone, or that now belongs to another run, reads `dev's window is closed`.

| Where | Keys |
|---|---|
| inbox | `n` new run, `t` review an untrusted workflow.rb, up/down select, Enter answer, or read a blocked run's text (or say why not), or resume a stale run (then `y`/`n`), `d` dismiss a blocked run, `D` detach a run `[in a terminal]` (then `y`/`n`), `v` run view, `r` runs list |
| answer form | Tab or right/left pick the exit, Enter newline, Backspace, Ctrl-O read the question in full, Ctrl-S submit, Ctrl-R bring back a refused draft (shown when there is one), Esc cancel |
| runs list | up/down select, Enter or `v` run view (Enter resumes a stale run, then `y`/`n`), `c` clean the run, `D` detach a run `[in a terminal]` (then `y`/`n`), `n` new run |
| run view | up/down pick a step, Enter its result, `g` the agent's tab, `a` answer, `r` resume (a stale run), `d` dismiss (a blocked run), `D` detach (a run `[in a terminal]`, then `y`/`n`), `c` clean |
| pager | up/down, space or PgDn/PgUp, Home/End or `g`/`G`; `t` trusts, in the workflow.rb pager |
| everywhere | Esc back one level; `q` quits (except in the form, where it is text); Ctrl-C quits |

The bottom line is a bar of buttons, one per key, so the TUI works on a phone over SSH: a tap sends the key, a tap on an entry selects it and a second opens it, a swipe or the wheel scrolls. Under 60 columns, entries get taller. With mouse reporting on, most terminals select text only with Shift held.

The layers are `Wf::Tui::App` (pure state and `update`), `Frame` (the screen as exact-size lines, which tests read), `Input`, `Buttons` and `Painter` (the only escape-code writer). The view models under `lib/wf/views/` are gem-free and shared with `wf inbox` and `wf show`. The TUI reads the store and writes only through the owner write path; it never talks to the runner, except that `D` runs `wf detach`, which signals it.

## Multiplexers

wf runs each agent in a terminal multiplexer, where you can watch it and type to it. A workflow picks one with a line at the top of `workflow.rb`, next to `worktree`:

```ruby
mux :herdr                   # the default, same as no mux line
mux :tmux                    # your default tmux server
mux :tmux, socket: "agents"  # the server `tmux -L agents` reaches
```

There is no machine default and no detection: the same workflow uses the same multiplexer wherever it is started. `socket:` is a name of letters, digits, `_` and `-`. `mux :tmux, session:` is gone (each run gets its own session) and is a load error that says so.

What each one gives you:

| | herdr | tmux |
|---|---|---|
| A run's agents | tabs, in the herdr workspace around the run's worktree | windows of the run's own tmux session |
| Agent status | yes: a turn ends when the agent has posted and herdr reports it idle | no: a turn ends when the agent posts its result, or at its `turn_timeout` |
| After a reboot | herdr reopens its tabs and agents, and the daemon waits for it and adopts them | nothing comes back; the agent is reopened with the log so far |
| Notifications | herdr's | a tmux message on every attached client |

**Each run keeps its own multiplexer and server.** `workflow.bound` records it (`mux: {"kind": "tmux", "socket": null}`, `null` meaning the default server), and everything after the start uses that record, never the workflow as it reads now and never the caller's `$TMUX`: the runner, `wf resume`, `wf clean`, the TUI's `g`, the daemon and background runs. A log from before wf recorded it is a herdr run. `session.opened` records the window and pane ids in neutral words (`window_id`, `pane_id`, `mux`), and `group.opened` the session's id; readers still take the older `tab_id`.

`wf status` and `wf show` say which multiplexer holds each agent:

```
session:  dev tmux window @3 pane %7 status -          # wf status
sessions                                               # wf show, and the TUI's run view
  dev  tmux  window @3  pane %7  -
```

`wf daemon status` lists every multiplexer wf knows, whether or not a run uses it (`--json` has them under `"muxes"`, and keeps `"herdr"` for older clients):

```
daemon    running since 09:12 (wf 0.6.0, pid 41822)
herdr     up
tmux      installed (3.7b)
hooks     none
agents    CLAUDE_CONFIG_DIR=/path/to/claude-config
runs      1 live, 0 paused
```

herdr's line is `up`, `unreachable`, `not installed`, or `waiting` while recovery waits for it; tmux's is `installed (<version>)` or `not installed`. Recovery waits only on herdr: a tmux run is recovered at once.

### Running on tmux

- **A session per run**, with or without a worktree, named `wf-<project>-<run>` (`<project>` is `$WF_PROJECT` when set, otherwise the name of the directory the run started in; anything outside letters, digits, `_` and `-` becomes `_`): `wf-storefront-r-c41a`. Each role gets a new window, opened without moving your client, and the session's first, empty window is closed once the first agent's is open; each is named `<run>/<role>` (`r-c41a/dev`), and the runner prints `dev launched in tab r-c41a/dev (@3)`. wf finds sessions, windows and panes by the ids tmux gives them (`$1`, `@3`, `%7`), and tags each agent window with its run (the window option `@wf_run`); the name is only for you. If a session with that name already exists, the run is refused. Attach with `tmux attach -t wf-storefront-r-c41a` (`tmux -L <socket> attach …` for a `socket:` run), or use the TUI's `g`.
- **The agent is typed into the window's shell**, as with herdr, so when the agent exits the window and its shell stay for you to read. Only `PATH` and the command are typed; the whitelisted variables are given to the window as it opens, so none of their values lands in the shell's history or scrollback. A window that would open anywhere but the agent's directory (tmux falls back to `$HOME`) is closed and the agent is not started.
- **The first prompt waits** for the agent to hold the pane's foreground (up to 60 seconds), then 1 more second for its screen to settle, and is pasted as one bracketed paste followed by Enter. Later prompts wait for the foreground too, without the settle.
- **Turns end on the result or the timeout.** tmux can't say whether an agent is busy or idle, so a turn ends when the agent posts (`wf done`, `wf blocked`, ...), when the agent exits, or at `turn_timeout` (30 minutes by default), after which wf reminds it as usual (`no_result_retries`). The runner warns once when the workflow has not set one: set `limits turn_timeout:` to what a turn should take. An owner's answer to `wf ask` is typed in as soon as it is recorded, since wf can't wait for the agent to go idle.
- **Claude Code's folder trust.** The first time Claude Code starts in a directory it has not been told to trust, it asks "Is this a project you created or one you trust?", and the default answer is "No, exit". wf can't tell that dialog from a ready prompt: it pastes the first prompt and presses Enter, which picks "No, exit", the agent quits and the run ends blocked (`harness_exited`). Every worktree run starts in a new directory (`<state root>/worktrees/<run>`; `wf where` shows the state root), so trust a parent once, before the first run: start `claude` in the state root (or the project, for a run without a worktree), accept the dialog and quit. Claude Code trusts a directory's subdirectories with it. Check other agent CLIs for a first-run dialog the same way.
- **After a tmux server restart or a reboot**, nothing is restored: every agent is gone and tmux numbers its ids from `$0 @0 %0` again, so a window with a recorded id but another run's tag (or none) counts as gone. `wf resume <run>`, or the daemon's recovery, reopens the run's session under the same name, with a new window for the agent and the log so far in its prompt. tmux-resurrect and similar plugins are not used.
- **Which server.** By default, runs use your default tmux server, so they show in `tmux ls` and the TUI can switch to them. A `socket:` server is kept apart (`tmux -L agents ls`). wf runs tmux with `TMUX` and `TMUX_PANE` removed, so a run started from inside tmux does not follow that pane's server. If you move the default server with `TMUX_TMPDIR`, it is carried to background runs; run `wf daemon install` again so the user service carries it too. A `-L` server still reads your `~/.tmux.conf`.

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

## Releasing

Bump `VERSION` in `lib/wf.rb` (and add `skill/wf-migrate/<version>.md` if workflows change), commit, then tag and push:

```sh
git tag v0.4.0 && git push origin v0.4.0
```

`.github/workflows/release.yml` runs the tests (`rake test`, as `bin/test` does) in eight jobs, each with Ruby from mise, the gems from `bundle install` and its `SHARD` of the tests. They are skipped for a commit an earlier run of the workflow passed, so tagging the commit a dry run has just passed takes seconds. When all eight pass, `bin/release-assets <tag> dist` (which refuses a tag that is not `v` + `VERSION`) builds `wf.gem` and `wf.gem.sha256` beside a copy of `install.sh`, and all three go on the tag's GitHub release, where `wf self-update` finds them. Then, when the repository has a `HOMEBREW_TAP_TOKEN` secret (a token that can push to the tap), `bin/homebrew-formula` writes the tap's `Formula/wf.rb` for the tag and the workflow pushes it. The tap is the `HOMEBREW_TAP` variable, default `kjlape/homebrew-tap`, which `brew` knows as `kjlape/tap`. The formula installs the tag's source with its own `bin/install-gem`, the dependencies from resources pinned to `Gemfile.lock`'s CHECKSUMS and brew's `opt/ruby`, labelled `homebrew`; `wf self-update` leaves such a wf to `brew upgrade`.

To try the workflow before tagging, run it by hand on a branch:

```sh
gh workflow run release.yml --ref <branch>
```

That dry run runs the tests and builds the assets for `v` + `VERSION`, and publishes nothing: no release, no tap update.

## Tests

The dev toolchain (Ruby and herdr) is pinned to exact versions in `mise.toml` and locked, with each platform's download URL and checksum, in `mise.lock`; the gems are locked in `Gemfile.lock`. `mise install` then `bundle install` sets it up. After changing a version in `mise.toml`, run `mise lock` and commit both files.

```sh
rake            # unit tests + acceptance tests (fake adapter, fake clock, no network), files side by side;
                # JOBS=<n> at once, TEST=<file> for one, TESTOPTS='-n /name/' to filter, SHARD=1/4 for a share
rake at         # acceptance tests only (acceptance/NNN-*/)
rake smoke      # real herdr, stub agent, no model; skips when herdr is absent
rake smoke:tmux # real tmux on its own -L server (killed after), stub agent, no model; skips when tmux is absent
rake smoke:hooks  # hook adapters against the real services; WF_SMOKE_GITHUB_REPO=<throwaway repo>, skips without it or gh auth;
                  # WF_SMOKE_WAIT=<seconds> waits that long for you to 👍 an option on the issue
```

`rake smoke:tmux` never touches your own tmux server. It uses the `tmux` on `PATH`, which `mise.toml` does not pin: a mise tmux first on `PATH` here would be a different tmux from the one running your server, and tmux refuses a client whose protocol version differs from its server's. Its TUI checks attach a client through `script(1)` and are skipped without it. CI runs only `rake test`, which needs neither herdr nor tmux.

See `wf-dev-brief.md` for the design, and `ITERATION-5.md` for the parts of it (the edge table, `on`/`requires:`/`judge`, the static graph checks) that plain Ruby replaced. `DECISIONS.md`, `LEAKS.md` and `SPIKES.md` record what each iteration decided and found.
