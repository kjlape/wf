#!/usr/bin/env bash
# A clean reboot without wf daemon stop (cycle daemon 15's finding): systemd
# SIGTERMs the daemon and its runs, and herdr may shut down first, under a
# run polling its agent. On a real machine herdr went first and the run
# ended in error; it must be left, as a crash leaves it, for recovery. Here
# the units' order stops wf's daemon before herdr, so the check stops herdr's
# service just before the reboot, as that machine's shutdown did. A in its
# agent turn sees herdr go and is left; B in its script step is SIGTERMed by
# the reboot. After boot the daemon recovers both: A adopts its agent in the
# same tab, B reruns its script, and both end done.
. "$(dirname "$0")/lib.sh"

daemon_up
lengths 90 90
a=$(start_bg turn); runs+=("$a")
b=$(start_bg script); runs+=("$b")
say "A $a (agent turn), B $b (script)"
wait_for 120 "A in its agent turn" has "$a" 'any(.type == "turn.started")'
wait_for 60 "B in its slow script" has "$b" 'any(.type == "script.started" and .payload.step == "slow")'
tab=$(wfsh "wf events $a | jq -sr 'map(select(.type == \"session.opened\")) | first | .payload.tab_id'")
# herdr saves its session a few seconds after a change (SPIKES.md), and the
# agent should be inside bin/think when herdr goes.
sleep 15
has "$a" 'any(.type == "step.reported")' && fail "A reported before herdr stopped; make bin/think longer"

say "herdr stops first"
wfsh 'systemctl --user stop herdr.service' || fail "systemctl --user stop herdr.service"
# A's runner, polling its agent, meets herdr gone and exits.
said() { wfsh "grep -qs 'run $a $1' ~/.local/state/wf/daemon/logs/*.log"; }
wait_for 30 "A's runner exited" said '\(left for recovery\|ended\)'
has "$a" 'any(.type == "run.ended")' && fail "A ended when herdr went away: $(wfsh "wf events $a | jq -c 'select(.type == \"run.ended\")'")"
said 'left for recovery' || fail "A's runner did not say it left the run for recovery"
has "$b" 'any(.type == "script.ended")' && fail "B's script ended before the reboot; make bin/slow longer"

# Short steps after boot: B's script reruns from the start, and A's agent
# runs bin/think again in its restored session.
lengths 20 10
say "systemctl reboot, no wf daemon stop"
"$SIM" systemctl-reboot >/dev/null
wait_for 120 "daemon back at boot" wfsh 'wf daemon status >/dev/null'
wait_for 600 "A recovered and done" ended_done "$a"
wait_for 300 "B recovered and done" ended_done "$b"

for r in "$a" "$b"; do
  has "$r" 'any(.type == "run.ended" and .payload.cause == "error") | not' || fail "$r has a run.ended{cause: error}"
done
has "$a" 'any(.type == "run.recovered" and .payload.kind == "agent" and .payload.step == "think")' \
  || fail "A has no run.recovered{kind: agent, step: think}"
has "$a" "(map(select(.type == \"run.recovered\")) | first | .seq) as \$r
          | any(.type == \"session.opened\" and .seq > \$r and .payload.adopted == true and .payload.tab_id == \"$tab\")" \
  || fail "A's agent was not adopted in its tab $tab after recovery"
has "$b" 'any(.type == "run.recovered" and .payload.kind == "script" and .payload.rerun == true)' \
  || fail "B has no run.recovered{kind: script, rerun: true}"
for r in "$a" "$b"; do
  has "$r" '[.[] | select(.type == "step.reported" and .payload.step == "mark")] | length == 1' || fail "$r not marked"
done
ok
