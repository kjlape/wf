#!/usr/bin/env bash
# Done check 2: after a power cut mid-run, the daemon comes back at boot and
# carries on a run in an agent turn (the same herdr tab, adopted) and a run
# in a script step (rerun); both end done with no owner action.
. "$(dirname "$0")/lib.sh"

daemon_up
lengths 45 45
a=$(start_bg turn); runs+=("$a")
b=$(start_bg script); runs+=("$b")
say "A $a (agent turn), B $b (script)"
wait_for 120 "A in its agent turn" has "$a" 'any(.type == "turn.started")'
wait_for 60 "B in its slow script" has "$b" 'any(.type == "script.started" and .payload.step == "slow")'
# herdr saves its session a few seconds after a change (SPIKES.md), and the
# agent should be inside bin/think when the power goes.
tab=$(wfsh "wf events $a | jq -sr 'map(select(.type == \"session.opened\")) | first | .payload.tab_id'")
sleep 12
has "$a" 'any(.type == "step.reported")' && fail "A reported before the cut; make bin/think longer"
has "$b" 'any(.type == "script.ended")' && fail "B's script ended before the cut; make bin/slow longer"

say "power cycle"
"$SIM" power-cycle >/dev/null
lengths 20 10
wait_for 120 "daemon back at boot" wfsh 'wf daemon status >/dev/null'
wait_for 600 "A recovered and done" ended_done "$a"
wait_for 300 "B recovered and done" ended_done "$b"

has "$a" 'any(.type == "run.recovered" and .payload.kind == "agent" and .payload.step == "think")' \
  || fail "A has no run.recovered{kind: agent, step: think}"
has "$a" "(map(select(.type == \"run.recovered\")) | first | .seq) as \$r
          | any(.type == \"session.opened\" and .seq > \$r and .payload.adopted == true and .payload.tab_id == \"$tab\")" \
  || fail "A's agent was not adopted in its tab $tab after recovery"
has "$b" 'any(.type == "run.recovered" and .payload.kind == "script" and .payload.rerun == true)' \
  || fail "B has no run.recovered{kind: script, rerun: true}"
has "$b" '[.[] | select(.type == "script.started" and .payload.step == "slow")] | length == 2' \
  || fail "B's slow script did not start a second time"
has "$a" '[.[] | select(.type == "step.reported" and .payload.step == "mark")] | length == 1' || fail "A not marked"
"$SIM" journal 200 | grep -q "recovered $a@" || fail "the daemon's journal has no 'recovered $a@proj'"
ok
