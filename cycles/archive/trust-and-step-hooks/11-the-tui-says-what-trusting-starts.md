# 11: the TUI says what trusting starts

Status: done.

- **Depends on:** 09. **Parallel with:** 10, 12, 13. **Lane:** H (TUI).
- **Size:** S, est ~65 LOC (bottom-up ~43 × 1.5). **Axis:** entry method.
- **Files:** `lib/wf/tui.rb` (`trust_it`, `reviewed`), `lib/wf/tui/app.rb` (`App::Reviewed`, `App::Trusted`), `lib/wf/tui/workflow_trust.rb`, `lib/wf/cli.rb` (`tui`'s lambda), README (the TUI paragraph). Tests: `test/tui_trust_test.rb`.

**Job:** When the owner trusts a workflow in the TUI, they see beforehand that runs will start, and afterwards which did, observed via the review screen and the notice.

## Behavior

- The review screen, with runs waiting for that digest: `trusting this starts 2 waiting runs` (`1 waiting run`), above the sha.
- After `t`, through `Waiting::Start` (09), the notice: `trusted; started r-3f2a`, `trusted; started 2 runs`, `trusted; started 1 of 2 runs: <the first reason>`, `trusted; 2 runs start once the daemon runs`. With none waiting, today's `trusted workflow.rb (<12 hex>)`.
- A workflow that changed while it was being read is re-reviewed as now; nothing starts.

## Tests first

`test/tui_trust_test.rb`: `test_the_review_says_how_many_runs_trusting_starts`, then one test per notice, `test_trusting_with_nothing_waiting_says_what_it_always_did`, `test_a_workflow_changed_while_reviewed_starts_nothing`.

## Done when

The tests above and `rake test` pass.

## Decisions (made while building)

- **Starting runs in a thread** (new `lib/wf/tui/waiting_runs.rb`), as it takes up to half a minute a run. The notice is today's `trusted workflow.rb (<12 hex>)` at once, and the approved one when it's over. That one waits while the bottom line is taken: a form, a y/n question, an error, or another notice not yet cleared by a key.
- **Quitting, and `R`, wait for the runs being started,** after the terminal is restored, so Ctrl-C ends the wait. A run whose starter dies halfway is never tried again (09).
- **Quitting before the notice was shown** prints the outcome once the TUI's screen is restored and the wait is over: the lines `wf trust` prints (`Waiting::Start.lines`, which both use), and an error on stderr, as there. While it waits it says nothing, and what the bottom line already said isn't said again. After Ctrl-C it prints what is known by then: nothing of a trust whose runs are still being started, though some of them may have been. On `R` it prints before the new TUI starts, so it's on the terminal's own screen when that one quits.
- **An error** that isn't one run's is `trusted; <the error's first line>`.
- **Cases the approved notices don't name:** `trusted; 1 run starts once the daemon runs`; one run that fails, `trusted; started 0 of 1 runs: <reason>`; a daemon that stops halfway, `trusted; started 1 of 2 runs: 1 run starts once the daemon runs`.
- **The review's line** is the pager's first, with a blank line before the sha.

## Deployment

Not applicable.
