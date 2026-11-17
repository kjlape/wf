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
wf events        # the raw log (.wf/runs/<run>/events.jsonl)
```

To give each run its own git worktree (branch `wf/<run>` under `.wf/worktrees/`, shown in herdr as a workspace under the repo's), add one line at the top of `workflow.rb`:

```ruby
worktree                 # or: worktree base: "main"
```

A step can also be a script: its exit code decides the outcome (0 done, 2 escalate, anything else failed), its stdout is the result, and files it names by relative path (`bin/test`) are pinned at run start, so a verifier the agent edits is refused rather than run:

```ruby
step :verify, by: :script, run: "bin/test"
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

Inside its tab, the agent finishes a step with `wf done "<summary>"` or `wf blocked "<why>"`.

## Tests

```sh
rake            # unit tests + acceptance tests (fake adapter, fake clock, no network)
rake at         # acceptance tests only (acceptance/NNN-*/)
rake smoke      # real herdr, stub agent, no model; skips when herdr is absent
```

See `wf-dev-brief.md` for the design. `DECISIONS.md`, `LEAKS.md` and `SPIKES.md` record what each iteration decided and found.
