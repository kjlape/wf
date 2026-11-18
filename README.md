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
wf trust <digest>
wf run fix "add a copy-to-clipboard button"
wf status        # projection of the latest run
wf show          # the run view: header, one row per step, sessions, anomalies, the last 20 events
wf show <run> <ref>   # one blob in full, by a step row's ref (or any *_ref in the log); 8+ char unique prefix
wf events        # the raw log (.wf/runs/<run>/events.jsonl)
```

To give each run its own git worktree (branch `wf/<run>` under `.wf/worktrees/`, shown in herdr as a workspace under the repo's), add one line at the top of `workflow.rb`:

```ruby
worktree                 # or: worktree base: "main"
```

The workflow block is plain Ruby, run when the run starts. `step` is the one primitive: it asks a collaborator to do something, waits for the recorded result, and returns it as `Result(step, exit, text)`. Sequence, loops and branches are ordinary Ruby. `exits:` lists the outcomes your Ruby handles (default `[:done]`); any other outcome ends the run blocked. Anything the runner must know ahead of time (agents, scripts, humans, `worktree`, `mux`) is declared at the top of the file.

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
wf answer changes "Rename copyBtn to copyButton."   # for the latest run; --run <id> names one
wf answer approve "Ship it."
wf inbox                                            # what needs you, across runs; exit 1 if anything
```

`wf answer` is a thin wrapper over `Wf::Actions::Answer`, which the TUI uses too, so both answer with the same checks, codes and text.

`wf inbox` lists, newest run first: owner steps waiting for an answer (with the exact `wf answer` command, or `read-only` when the run is bound to another key), runs that ended `blocked` (reason and the first line of the last result text, such as `bin/deliver`'s refusal), and `stale` runs that the projection calls running but no runner holds, with the time of their last event. Questions and result text are cut to their first line, with `…` when more follows. It prints `nothing needs you` and exits 0 when empty.

`wf tui` is the same inbox, live: it shows `owner <key_id>` and the state directory, re-reads the store every second, and keeps the selection on the same run across redraws (up/down move it; `q` or Ctrl-C quits and restores the terminal). It refuses with exit 64 when there is no owner key. The layers are `Wf::Tui::App` (state and `update`), `Wf::Tui::Frame` (the screen as exact-size lines, which the tests read), `Wf::Tui::Input` (keys over `tty-reader`) and `Wf::Tui::Painter` (the only escape-code writer; it overwrites, never clears). Enter on a `waiting` entry you own opens the answer form: the question in full, the step's exits (Tab or left/right picks one), and a multi-line text box (Enter is a newline; empty text is allowed). Ctrl-S submits through `Wf::Actions::Answer`, the same path as `wf answer`, so it appends the same signed event; Esc cancels and writes nothing. A rejection stays on the form, verbatim. Enter on a read-only, `blocked` or `stale` entry only says why, on the bottom line.

`v` on any inbox entry opens its run view, and `r` lists every run (newest first, with workflow, state, step and age; Enter or `v` opens one). The run view is `wf show`'s screen, polled live: the header, the step rows (up/down pick one), the sessions, the anomalies and the event tail. Enter on a step row opens its result blob in a pager that wraps long lines and scrolls (up/down, space or PgDn/PgUp, Home/End or `g`/`G`), so a long verify output or review reads in full. On the run view of a `waiting` run you own, `a` opens the answer form; Esc and an answer return to the run view. Esc goes back one level everywhere; `q` quits everywhere but the form.

On a bounce, the next prompt lists the owner's text under `## Earlier steps`.

## Tests

```sh
rake            # unit tests + acceptance tests (fake adapter, fake clock, no network)
rake at         # acceptance tests only (acceptance/NNN-*/)
rake smoke      # real herdr, stub agent, no model; skips when herdr is absent
```

See `wf-dev-brief.md` for the design, and `ITERATION-5.md` for the parts of it (the edge table, `on`/`requires:`/`judge`, the static graph checks) that plain Ruby replaced. `DECISIONS.md`, `LEAKS.md` and `SPIKES.md` record what each iteration decided and found.
