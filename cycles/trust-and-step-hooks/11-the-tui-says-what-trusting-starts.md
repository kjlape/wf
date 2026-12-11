# 11: the TUI says what trusting starts

Status: not started.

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

None yet.

## Deployment

Not applicable.
