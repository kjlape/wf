# 09: trusting the workflow starts the waiting runs

Status: not started.

- **Depends on:** 08. **Parallel with:** 12. **Lane:** F.
- **Size:** M, est ~180 LOC (bottom-up ~120 × 1.5: the starter ~65, `wf trust` ~25, the daemon's sweep ~30). **Axis:** workflow step. Past 135, the daemon's sweep becomes its own slice.
- **Files:** new `lib/wf/waiting/start.rb`, new `lib/wf/daemon/waiting_loop.rb`, `lib/wf/waiting.rb`, `lib/wf/cli.rb` (`trust`, and `run`'s expected digest), `lib/wf/daemon.rb` (start and stop the loop), `lib/wf/daemon/ops/start.rb` (`digest`), README. Tests: new `test/waiting_start_test.rb`, `test/trust_test.rb`, new `test/daemon_waiting_test.rb`.

**Job:** When the owner types `wf trust`, the runs that were waiting for it start in the background, observed via `wf: r-3f2a started in the daemon (acme/storefront, fix)`.

## Behavior

**`Waiting::Start`**, shared by `wf trust`, the TUI (11), the daemon and the 👍 (14). Given a trusted digest it takes every waiting run with that digest, in every project (pitch decision 18), and for each:
1. skips it when its request is declined or expired (over 7 days since it was sent, or opened if it never was);
2. reads its directory's workflow again (`Bundle.read`): another digest means `outdated`, not started; a directory that's gone, `failed`;
3. marks it `starting` under the lock, so it's taken **once** whoever else is at it, and lets the lock go;
4. asks the daemon to start it (`{"op": "start", ..., "digest"}`): `started` with its run id, or `failed` with the daemon's reason. The daemon not running, or stopping, puts it back to `waiting`.

A run left `starting` by a process that died is not started again: `failed`, `wf stopped while it was starting`. At most once is the rule, since twice is two sets of agents.

**What's approved is what runs.** The `start` op's optional `digest` reaches the child as `WF_EXPECT_DIGEST`, and `wf run` refuses when the file it loaded is another, even a trusted one: `wf: workflow.rb changed before this run started`. The variable isn't passed on to what the run starts.

**Environment:** started by `wf trust` or the TUI, the caller's (`Daemon::ENV_KEYS`), as `wf run --background`. Started by the daemon or a 👍, the daemon's own; what the run was asked with isn't kept.

**`wf trust`**, after `wf: trusted <digest>` (approved; exits 0 always):
- `wf: r-3f2a started in the daemon (acme/storefront, fix)`
- then `wf: follow it with: wf show r-3f2a@acme/storefront, or wf tui`, or after several `wf: follow them with: wf tui`
- `wf: not started (acme/storefront, fix "rename the export menu"): <wf's reason>`
- `wf: not started (acme/storefront, fix "rename the export menu"): its workflow has changed since`
- `wf: 2 waiting runs start once the daemon runs (wf daemon start)`

With none waiting, its output is exactly today's.

**The daemon** starts what's waiting for code trusted meanwhile, at boot and about every 30 s, in a thread stopped as `HooksLoop`'s are; it logs `wf: <run> started in the daemon (<project>, <workflow>)`. It does nothing while recovery is holding or a stop is under way.

## Tests first

- `test/waiting_start_test.rb`: `test_trusting_starts_every_waiting_run_of_that_code_in_every_project`, `test_a_declined_or_expired_run_is_not_started`, `test_a_run_whose_workflow_changed_is_not_started`, `test_trusting_other_code_starts_nothing`, `test_two_starters_at_once_start_a_run_once`, `test_a_run_left_starting_by_a_dead_process_is_not_started_again`, `test_one_that_fails_does_not_hold_up_the_others`, `test_without_a_daemon_they_go_on_waiting`.
- `test/trust_test.rb`: one per line above, `test_wf_trust_with_nothing_waiting_says_what_it_always_did`.
- `test/daemon_waiting_test.rb`: `test_a_daemon_that_comes_up_starts_what_was_trusted_without_it`, `test_the_child_refuses_when_the_file_changed_to_other_trusted_code`, `test_a_stopping_daemon_starts_none`, `test_the_request_and_inputs_reach_the_run_unchanged`.

## Done when

A refused run starts with its own request and inputs after `wf trust`, once, whether the daemon was up or came up later; `rake test` passes.

## Decisions (made while building)

None yet.

## Deployment

Not applicable: inert with nothing waiting. A daemon from an older wf ignores `digest`; `wf daemon restart` after upgrading, as always.
