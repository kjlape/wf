# Cycle: the MVP TUI

Status: complete (08, r-3439). Written 2026-11-17 as ITERATION-6.md, then turned into a cycle the same day. It depends on iteration 5 (human steps, owner signing, `wf answer`) and on auto-delivery (`AUTO-DELIVER.md`).

## Goal

`wf tui` is where the owner works with wf. It identifies the owner by the iteration 5 key, shows what is waiting for them, and turns their actions into signed owner events. From here on, wf is built mostly by iterating on this TUI against real dogfood runs.

The log is the only interface between the TUI and the runner. The TUI reads the store, and it writes only through the same owner write path that `wf answer` uses. It never talks to the runner process directly. So the TUI, the runner, and later a native app can each change on their own.

The MVP is complete when `wf tui` does all of the following:
1. **Identity:** it shows the owner's `key_id` and refuses to start without a key.
2. **Waiting for you:** it lists open human steps, blocked runs and stale runs, updating live.
3. **Answer:** it answers a human step: pick it, pick an exit, write text, submit a signed answer.
4. **Run view:** it shows a run's projection and event tail, and opens blobs on demand.
5. **One end-to-end test** drives it with scripted keys through AT-7's bounce and approval.

Not in the MVP: starting runs from the TUI, controlling herdr tabs, notifications, more than one human, editing workflows, and remote state directories.

## How the cycle runs

Each iteration below is one dogfood run of the `fix` workflow, auto-delivered to `master` when the review approves and the tests pass. Iterations run in order: each one builds on what the previous one delivered.

```sh
exe/wf run fix "Build cycles/archive/tui-mvp/<NN-name>.md. Read cycles/archive/tui-mvp/00-overview.md first."
```

Every iteration follows these rules. Each iteration file repeats only what is specific to it.

- **Touch only `lib/`, `test/`, `exe/`, `README.md`, `DECISIONS.md`, `SPIKES.md`, `Gemfile`, `Gemfile.lock`, `wf.gemspec`, and this cycle's files. Never `workflow.rb` or `bin/`.** `bin/deliver` refuses changes there, so a run that touches them ends blocked rather than delivering.
- **Test-first, with a commit per meaningful step** (`AGENTS.md`). `rake test` must pass, with no AT changes unless the iteration says otherwise.
- **The view logic stays pure and gem-free** (`lib/wf/views/`), so a native app can embed it later. The store, the projection, and the signature-reading code stay dependency-free. Only `lib/wf/tui/` may require the TUI gem.
- **When the iteration is done, set its `Status:` line to `done (<run id>)`** in the same branch, so the cycle's progress is in git.
- **If the iteration needs a decision this file does not settle,** make the smallest choice, record it in `DECISIONS.md`, and say so in the `wf done` summary.

## Iterations

| # | Iteration | Delivers | Uses a gem |
|---|---|---|---|
| 01 | [inbox](01-inbox.md) | `Wf::Views::Inbox` and `wf inbox` | no |
| 02 | [run view](02-run-view.md) | `Wf::Views::Run` and `wf show <run>` | no |
| 03 | [answer action](03-answer-action.md) | `Wf::Actions::Answer`, shared by `wf answer` and the TUI | no |
| 04 | [gem spike](04-gem-spike.md) | A recommendation in SPIKES; **owner checkpoint** | evaluates |
| 05 | [TUI shell](05-tui-shell.md) | `wf tui` on the tty-\* trio: identity, the live inbox, quit | yes |
| 06 | [answer form](06-answer-form.md) | Answering from the TUI | yes |
| 07 | [run view in the TUI](07-tui-run-view.md) | The run view and blobs in the TUI | yes |
| 08 | [end to end](08-end-to-end.md) | Scripted keys through AT-7; the MVP is complete | yes |

Iterations 01 to 03 are useful on their own, as plain-text commands, before any gem is chosen. Iterations 05 to 07 each render one of those view models.

## Owner checkpoints

- **After 04 (done):** the owner picked the tty-\* trio over the spike's recommendation (`ratatui_ruby`): pure Ruby, no Rust toolchain, no LGPL. The cost is that wf owns frame building and painting, and tests read a pure `Frame` instead of a headless terminal (see 05).
- **Before 06, by hand (this is a gate change):** add a second workflow to `workflow.rb` that still asks the owner, so the TUI has real human steps to answer:
  ```ruby
  workflow :gated do
    loop do
      step :build,  by: :dev,      prompt: "Implement the request. Commit your work on the run's branch."
      step :verify, by: :tests
      step :review, by: :reviewer, prompt: "Review the change for correctness."
      ok = step :approve, by: :owner, prompt: "Deliver it, or send it back with changes?", exits: [:approve, :changes]
      break if ok.exit == :approve
    end
    step :deliver, by: :deliver
  end
  ```
  It needs `human :owner` at the top, and `wf trust` for the new digest. From 06 on, the iterations can be run with `wf run gated …` and answered from the TUI.

## Decisions carried over from ITERATION-6

### Where the TUI runs (non-blocking)

Recommendation: `wf tui` is a plain command you run in any terminal, such as a herdr tab of its own. Nothing in the MVP depends on where it runs.

Owner:

### One state directory or many (non-blocking)

Recommendation: the MVP reads the directory it was started in, or `WF_STATE_DIR`. A user-level list of known state directories comes after the MVP, as soon as dogfooding shows it's needed.

Owner:

## What the MVP lacks (candidates for the next cycle)

Found while building and testing the cycle, before much real dogfooding; dogfooding should reorder this list.

- **Answers wait for a poll.** The TUI re-reads the store once a second, and only reads whole logs. A watch on the state directory (or reading only new lines) would make it feel live and keep it cheap with many runs.
- **The text box has no cursor movement** and no paste handling beyond typed characters; long answers are easier with `wf answer` and stdin.
- **`q` is text in the form**, so quitting from the form is Esc then `q`, or Ctrl-C.
- **One state directory.** The TUI reads the directory it started in or `WF_STATE_DIR` (overview decision); a user-level list of directories is the next step when there is more than one repo.
- **Staleness is per directory**, from the run lock (DECISIONS, Iteration 6 slice 1). `wf answer --run <old>` can still append to a crashed older run while a newer one holds the lock; recording the run id in the lock would fix both.
- **No wide characters**: one character is one column in the Frame, so CJK or emoji in a question misalign.
- **Out of the MVP by design:** starting runs from the TUI, herdr tab control (jump to an agent's tab from the run view), notifications when something starts waiting, more than one human, editing workflows, remote state directories.
