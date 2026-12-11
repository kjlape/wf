# 10: a run typed again is turned away once

Status: done.

- **Depends on:** 09. **Parallel with:** 11, 13. **Lane:** F.
- **Size:** S, est ~50 LOC (bottom-up ~33 × 1.5). **Axis:** business rule.
- **Files:** `lib/wf/waiting.rb`, `lib/wf/cli.rb` (`run`), README. Tests: `test/waiting_cli_test.rb`.

**Job:** When the owner, out of habit, types the run again after trusting it, wf says it already started instead of starting a second, observed via the line on stderr and the second `wf run` starting one.

## Behavior

In `CLI#run`, after the workflow has loaded and its inputs check out, for the same run (08):
- **Started by trusting and still live, first time:** exit 1, nothing started: `wf: this run already started when the workflow was trusted: r-3f2a. Run the same command once more to start another`. Qualified (`r-3f2a@acme/storefront`) as `wf run --background` names it, when it's another project's. The second time, it runs.
- **Still waiting** (trusted with no daemon up, or a start that went back to waiting): it's typed by hand, so it's taken off the list (`withdrawn`) and runs. One being started at that moment counts as started.
- The daemon's own child (`Daemon.child?`) is never checked, or it would turn itself away. Nor is a run that ended.

## Tests first

`test/waiting_cli_test.rb`: `test_the_same_run_typed_after_trusting_started_it_is_turned_away_once`, `test_the_second_time_it_starts`, `test_a_different_request_is_not_turned_away`, `test_one_whose_run_ended_is_not_turned_away`, `test_the_daemons_child_is_not_turned_away`, `test_typing_a_waiting_run_by_hand_takes_it_off_the_list`.

## Done when

The tests above and `rake test` pass.

## Decisions (made while building)

- **Looked at twice:** before anything is set up or handed to the daemon, and again, under one lock with taking it off the list, as the run starts. So a run the daemon takes in between is turned away rather than run twice.
- **With `--background`** a waiting run is marked `starting` while the daemon is asked, so nothing else starts it. It then is `withdrawn`; or `waiting` again, when the daemon says it didn't start it. When the daemon doesn't answer it may have started, so it's `withdrawn`.
- **One still being started has no id yet,** so the line leaves out `: r-3f2a`. The owner hasn't seen that form.
- **Once is per run that trusting started,** whoever typed it and wherever: turned away in the background, it starts in the foreground.
- **The same run is one at the same code:** typed at code changed (and trusted) since, it isn't turned away.
- **A paused or stale run isn't live,** so it turns nothing away (decision 17).

## Deployment

Not applicable.
