# AT-11: an agent tab adopted

Breadcrumb for cycle resume 02. AT-7's build, review and approve loop. The
runner dies while the reviewer works on its first turn
(`stop_after: agent.signaled reviewer busy`). The fake reviewer goes on
working while no runner holds the run (`stale_ticks: 2`): its `wf done` is
refused (the run is not live, `post` exit code 67 in the harness) and it goes
idle. A new runner resumes the run: `session.opened{adopted: true}` for the
same tab (fake-tab-2), no second turn 1, `turn.ended{no_result}` as the
agent is idle with nothing accepted, the ordinary reminder as turn 2, the
reviewer's post, then round 2 as in AT-7, where the reviewer's turn is still
"new since your last turn" because an adopted tab keeps what it was shown.
One reviewer tab in all.
