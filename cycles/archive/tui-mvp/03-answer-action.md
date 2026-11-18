# 03: the answer action, shared by `wf answer` and the TUI

Status: done (r-ddd6).

## Goal

One function that answers a human step, so the TUI (iteration 06) and `wf answer` cannot drift apart. This is a refactor with a test that pins equivalence, and the behavior does not change.

## Behavior

**`Wf::Actions::Answer.call(store:, run:, exit:, text:, key:, clock:)`** does everything `wf answer` does after it parses its arguments:
- it finds the open human step;
- it runs the write path's checks, with the same exit codes and the same error text;
- it signs with `key`, then appends.

It returns `Ok(event)` or `Rejected(code, message)`. It never raises for an expected rejection. Callers render the message, unchanged.

`lib/wf/answer.rb` (the CLI) keeps only argument parsing, the `WF_ROLE` refusal, key loading, and output. It calls the action for everything else.

## Tests

- The existing `wf answer` tests pass unchanged.
- For the same store and inputs, the action and the CLI append byte-identical events: same payload, author, `key_id`, and a signature that verifies.
- Every rejection code (64 to 68, and 65 for the wrong key) comes back as `Rejected`, with the CLI's text.

## Done when

`wf answer` is a thin wrapper over `Actions::Answer`, and `rake test` passes.
