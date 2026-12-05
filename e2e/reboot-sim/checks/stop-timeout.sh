#!/usr/bin/env bash
# Done check 4: wf daemon stop --timeout 1m against a script step that runs
# longer stops it mid-step (exit 1, nothing recorded for the step, no pause),
# and the next wf daemon start recovers the run, rerunning the step.
. "$(dirname "$0")/lib.sh"

daemon_up
# Longer than the timeout and the time it takes to get there.
lengths 30 150
b=$(start_bg script); runs+=("$b")
say "B $b (script, 150 s)"
wait_for 60 "B in its slow script" has "$b" 'any(.type == "script.started" and .payload.step == "slow")'

say "wf daemon stop --timeout 1m --why e2e"
started=$SECONDS
rc=0; out=$(wfsh 'wf daemon stop --timeout 1m --why e2e 2>&1') || rc=$?
took=$((SECONDS - started))
say "stop exited $rc after ${took}s"
[ "$rc" = 1 ] || fail "wf daemon stop exited $rc, not 1: $out"
[ "$took" -ge 55 ] || fail "the stop returned after ${took}s, before its 1m timeout"
has "$b" 'any(.type == "script.ended")' && fail "B's script was recorded as ended"
has "$b" 'any(.type == "run.paused")' && fail "B was paused, not stopped"
[ "$(state "$b")" = running ] || fail "B is $(state "$b"), not running (stale)"
wfsh 'systemctl --user is-active wf-daemon.service' >/dev/null && fail "the daemon did not exit after the stop"

lengths 30 5
wfsh 'wf daemon start' >/dev/null || fail "wf daemon start"
wait_for 120 "B recovered and done" ended_done "$b"
has "$b" 'any(.type == "run.recovered" and .payload.kind == "script" and .payload.step == "slow" and .payload.rerun == true)' \
  || fail "B has no run.recovered{kind: script, step: slow, rerun: true}"
has "$b" '[.[] | select(.type == "script.started" and .payload.step == "slow")] | length == 2' \
  || fail "B's slow script did not start a second time"
ok
