#!/bin/sh
# Fix C: a change that touches the delivery gate (workflow.rb, bin/) ends at
# an owner step the TUI can answer, instead of a refusal the owner has to
# merge by hand in a shell.
#
# Run this one first. It touches workflow.rb and bin/deliver (the gate), so it
# is the last change that has to be merged by hand: the run ends blocked at
# deliver, then the owner runs
#   git merge --ff-only wf/<run> && rake test
#   exe/wf dismiss <run> "merged by hand at <sha>"
#   exe/wf trust <digest>      # the next wf run prints it
# After that, 01 and 02 can be approved from the TUI.
set -eu
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"

request=$(cat <<'REQUEST'
Let the owner deliver a change that touches the delivery gate (workflow.rb or bin/) by answering an owner step, so it can be done from the TUI instead of a hand merge in a shell. Today bin/deliver refuses it ('not delivered: the change touches the delivery gate, which only the owner merges: ...'), or, when the change edits bin/deliver itself, the runner refuses the pinned script ('wf: not run: bin/deliver ... changed since the run started'), and the run ends blocked.

bin/deliver: when it refuses for the gate, print the refusal line as today, then the gate diff (git diff master...HEAD -- workflow.rb bin/), cut at 200 lines with a note giving the full command. Add a --gate flag: with it, bin/deliver skips only the gate refusal and keeps every other check and the lock (not on a branch, uncommitted changes, main checkout not on master, nothing to deliver, behind). On success with --gate it prints 'delivered <branch> to master at <sha> (gate change approved by the owner)', and when workflow.rb changed, a second line 'trust it: wf trust <digest>' with the digest wf computes for workflow.rb (read lib/wf/trust.rb and the loader for how).

workflow.rb: declare script :deliver_gate whose run: is a lambda returning "#{ctx.invocation_dir}/bin/deliver --gate", so it runs the main checkout's bin/deliver (master's, trusted) rather than the branch's, and is not pinned (callable run: values are not). In fix and gated (build_until_delivered), and in cycle where undelivered_N is asked today, when deliver escalates with text starting 'not delivered: the change touches the delivery gate' or 'wf: not run:', run an owner step instead of ending the run: step :gate (gate_N in cycle), by: :owner, exits: [:merge, :stop], whose prompt has, first line, 'This change touches the delivery gate; read it before you merge:', then deliver's text (the refusal and the diff), then 'merge: deliver it to master now. stop: end the run; nothing is merged.' On merge, run step :deliver_gate, by: :deliver_gate, exits: [:done, :escalate, :failed]; done ends the round as a delivery does, behind goes back to build as today, anything else halts with its text. On stop, halt with 'the owner stopped the run at the gate'. Only the trusted workflow already running can call --gate, and only after a signed owner merge; an agent cannot reach it. Keep everything else in the three workflows as it is.

Test-first: test/deliver_test.rb for the diff in the refusal, --gate delivering a gate change, --gate still refusing a dirty worktree and a behind branch, and the trust line; test/cycle_workflow_test.rb with the stub scripts for fix (gate refusal, owner merge, deliver_gate done, run done), owner stop (halts, master unchanged), a 'wf: not run:' refusal reaching the gate step, and cycle's gate_N. AT-1 to AT-8 must pass unchanged. Update the workflow.rb header comment, README's delivery section, AUTO-DELIVER.md, and add a DECISIONS line. bin/deliver will refuse this change itself because it touches the gate; that is expected, and the owner merges this one by hand.
REQUEST
)

exec exe/wf run fix "$request"
