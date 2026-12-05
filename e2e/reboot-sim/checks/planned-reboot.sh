#!/usr/bin/env bash
# Done check 3: wf daemon stop before a planned reboot waits for an agent
# turn (A) and a script step (B) to end, and pauses them and a terminal run
# in an owner step (C); all three stay paused across the reboot, and
# wf daemon resume --all carries each on from the step after its pause.
. "$(dirname "$0")/lib.sh"

daemon_up
lengths 30 30
a=$(start_bg turn); runs+=("$a")
b=$(start_bg script); runs+=("$b")
# C runs in a terminal: its own session, no daemon.
c=$(wfsh 'setsid -f wf run owner e2e >.e2e/c.log 2>&1 </dev/null; for i in $(seq 1 50); do
            id=$(grep -o "run r-[0-9a-f]*" .e2e/c.log | head -1 | cut -d" " -f2); [ -n "$id" ] && break; sleep 0.2; done
          echo "$id"')
[ -n "$c" ] || fail "C did not start: $(wfsh 'cat .e2e/c.log')"
runs+=("$c")
say "A $a (agent turn), B $b (script), C $c (terminal, owner step)"
wait_for 120 "A in its agent turn" has "$a" 'any(.type == "turn.started")'
wait_for 60 "B in its slow script" has "$b" 'any(.type == "script.started" and .payload.step == "slow")'
wait_for 60 "C at its owner step" has "$c" 'any(.type == "step.entered" and .payload.to == "ask")'

say "wf daemon stop --why e2e"
out=$(wfsh 'wf daemon stop --why e2e 2>&1') || fail "wf daemon stop exited $?: $out"
say "stopped"
for r in "$a" "$b" "$c"; do
  has "$r" 'any(.type == "run.paused" and .payload.why == "e2e")' || fail "$r has no run.paused{why: e2e}"
done
has "$a" '(map(select(.type == "run.paused")) | last | .seq) as $p
          | any(.type == "step.reported" and .payload.step == "think" and .seq < $p)' \
  || fail "the stop did not wait for A's turn to report"
has "$b" '(map(select(.type == "run.paused")) | last | .seq) as $p
          | any(.type == "script.ended" and .payload.step == "slow" and .payload.rc == 0 and .seq < $p)' \
  || fail "the stop did not wait for B's script to end"
has "$c" 'map(select(.type == "run.paused")) | last | .payload.waiting == "owner"' \
  || fail "C did not pause waiting on the owner"
wfsh 'systemctl --user is-active wf-daemon.service' >/dev/null && fail "the daemon did not exit after the stop"

say "reboot"
"$SIM" reboot >/dev/null
wait_for 120 "daemon running after the reboot" wfsh 'wf daemon status >/dev/null'
sleep 5
for r in "$a" "$b" "$c"; do
  [ "$(state "$r")" = paused ] || fail "$r is $(state "$r") after the reboot, not paused"
  has "$r" 'any(.type == "run.recovered")' && fail "$r was recovered; a paused run is not"
done

# The container keeps the host's boot id, so the stop request outlives this
# simulated reboot (a real reboot drops it); wf daemon start clears it.
wfsh 'wf daemon start' >/dev/null || fail "wf daemon start"
out=$(wfsh 'wf daemon resume --all 2>&1') || fail "wf daemon resume --all: $out"
say "resumed: $(tr '\n' ' ' <<<"$out")"
wait_for 60 "C live again at its owner step" has "$c" 'any(.type == "run.resumed")'
sleep 3
wfsh "wf answer --run $c done ok" >/dev/null || fail "wf answer --run $c done"
for r in "$a" "$b" "$c"; do
  wait_for 300 "$r done" ended_done "$r"
  next_step_is "$r" mark || fail "$r's first step after its pause is not mark"
done
ok
