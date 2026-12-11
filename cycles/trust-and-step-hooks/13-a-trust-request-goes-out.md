# 13: a trust request goes out

Status: not started.

- **Depends on:** 01, 02, 08, 09, 12. **Parallel with:** 10, 11, 16. **Lane:** G.
- **Size:** M, est ~170 LOC (bottom-up ~113 × 1.5). **Axis:** workflow step.
- **Files:** new `lib/wf/hooks/kinds/trust.rb`, `lib/wf/hooks/kinds.rb` (one line), `lib/wf/waiting.rb`, `lib/wf/hooks/{command,health}.rb` (the listing), README. Tests: new `test/hooks_trust_test.rb`, `test/hooks_command_test.rb`.

**Job:** When a run is refused, the owner's GitHub gets a request showing what would run, observed via the fake adapter's `forward` and `add` calls.

## Behavior

- **`outgoing`:** each open request with a run still waiting, for a hook that sends `trust`. Key `<request id>@<project>`, kind `trust`, protocol 2, body from `Waiting::Page`. All runs waiting by then are on its first page. The first hook to send it sets the request's `sent_at`.
- **Before the pass ends up forwarding nothing:** a request whose code got trusted meanwhile, or all of whose runs left, never goes out.
- **`{"too_long": true}`:** forwarded again at once as the too-long page; the item is marked so, and nothing on it can ever be an answer.
- **`update`:** a run added since gets one `add`, id the run's own (`w-2`), kept on the item once posted. `posts` from `forward` and `add` are kept on the item, merged, for the check in 14. An `add` that fails is tried on the next pass.
- **`ended`** here covers what doesn't need an answer (14 and 15 add theirs): the request trusted in wf (`Trusted in wf. Started run r-3f2a.`, `Trusted in wf, but the run didn't start: <reason>`, the several-run form); 7 days since it was sent (`Expired after 7 days. Nothing was trusted or started.`, its waiting runs `expired`); every waiting run's directory gone (`Closed: the project isn't where it was any more. Nothing was trusted or started.`). While runs are `starting`, or trusted and waiting for the daemon, it stays open.
- All signals are left alone until 14.
- **`gone`:** a deleted item isn't polled; another refusal of one of its runs opens a new request.
- A public repository's refusal and an old adapter's show as `not forwarded`, as any `{error}`.

**Closing several runs:** the opening, `Started 2 of 3 runs.`, a blank line, then a line each: `- r-3f2a: fix, "add a copy-to-clipboard button"`, `- not started: fxi, "raise the upload limit": no workflow :fxi`, `- waiting on a new request: gated, "drop the old API": its workflow has changed since`. Requests and reasons are cut at 200 characters and can't be markup (`Visible`, one line).

## Tests first

`test/hooks_trust_test.rb`: `test_a_refused_run_goes_out_once_where_the_hook_sends_trust`, `test_a_second_run_is_added_to_the_open_item_once`, `test_runs_refused_before_the_first_pass_share_the_first_page`, `test_code_trusted_before_the_pass_sends_nothing`, `test_a_page_too_long_goes_out_without_the_react_comment`, `test_trusting_in_wf_closes_it_saying_what_started`, `test_several_runs_are_listed`, `test_it_expires_after_seven_days_and_its_runs_never_start`, `test_a_refusal_after_expiring_asks_again`, `test_a_deleted_item_is_not_sent_again_until_another_refusal`, `test_two_hooks_each_get_an_item`, `test_two_projects_with_the_same_code_each_get_their_own`, `test_a_project_never_run_before_goes_out_too`.

## Done when

With the fake adapter: a refused run's request goes out once, a second run is added, and trusting in wf closes it with what started; `rake test` passes.

## Strings to show the owner before this merges

Under a hook in `wf hooks`, up to three: `waiting for trust: fix "rename the export menu" (acme/storefront), 2h ago`.

## Decisions (made while building)

None yet.

## Deployment

Not applicable: needs `sends = [..., "trust"]`. Both adapters still refuse trust requests until 16 and 17.
