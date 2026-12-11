# 13: a trust request goes out

Status: done.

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

Also new, closing an item: `Trusted in wf.` alone, and `it expired after 7 days` as why a run didn't start (both under Decisions).

## Decisions (made while building)

- **A request's id has 16 hex digits** (08 had 4), so none comes again. A hook's state keeps closed keys for good, so a reused one would never go out; and an adapter finds an item by its key, so it could take an old item, with other code on it, for the new request's.
- **What's first tried to be sent is kept** in the hook's state (`drafts`) until it's out, and sent again as it was. A failed or timed out `forward` may have posted some of it, or all; another text's parts after that could leave code out, or a run that nobody was shown.
- **A deleted item's request goes out again as it is**, not as a new request, once a run is refused for its code again (`refused_at`): another hook may have an item for it, which a new request would leave with no approved words to close it with. Its 7 days start over.
- **Only the project's own runs are compared with.** A state root can have several projects' runs: an agent's `wf run` gets its run's `WF_STATE_DIR`, whatever project it's typed in. A run's project is that of the directory it was started in; one whose directory is gone isn't compared with.
- **A request whose waiting runs have no directory** ends as `gone`, its runs `withdrawn`, so it can be asked again.
- **An item whose request is no longer kept** (no pass within 7 days of its end, or `rm -r`) closes with `Trusted in wf.` if its code is trusted, else as expired once 7 days have passed since it went out.
- **`Trusted in wf.` alone** too when the only runs left were typed by hand. Those aren't listed or counted among several.
- **Trusted in time, but its run expired** with no daemon to start it: `Trusted in wf, but the run didn't start: it expired after 7 days`, as `Nothing was trusted` wouldn't be true.
- **`waiting on a new request`** is said of a run only when there is one, at the code that's there now. Until 15 that's after it's refused again; else it's `not started`.
- **In a closing comment** what a service could take for markup in a run's words (formatting, HTML, mentions, references, links) is named as `Visible` names what hides: `<U+0040>octocat`. The adapters post that comment as it is.
- **A hook that no longer sends trust requests** adds no runs to the items it has, and still closes them.
- A run whose `add` is too long for the service makes the hook failing: it must not be taken for shown.
- **The listing in `wf hooks`** leaves out runs whose code is trusted already: they wait for the daemon.

For 14: an item's `runs` are the ids it shows, `digest` the code it's about, `posts` what the adapter said of wf's posts, left out when it said nothing (then nothing may be approved), and `too_long`. A 👍 mustn't count where the hook's `sends` no longer has `trust`, though its items are still polled. `closing` gives no note for a held answer, as none is held yet; `started(how, request)` takes the other openings. For 15: `Waiting#end!` ends a request.

## Deployment

Not applicable: needs `sends = [..., "trust"]`. Both adapters still refuse trust requests until 16 and 17.
