#!/bin/sh
# Cycle UX fix D: a by-hand slice's checkpoint gets a `done` exit, so the
# owner marks the slice done from the TUI instead of editing its Status: line
# in a shell. Found by tui-v2 07: r-2d68 asked checkpoint_7 to checkpoint_9,
# because `again` re-picks until the Status: says done and the TUI cannot
# write it.
#
# Touches the gate (workflow.rb, bin/cycle). The run stops at its gate step:
# read the diff in the TUI (ctrl-o), answer merge, then trust the new
# workflow.rb with t.
set -eu
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"

request=$(cat <<'REQUEST'
Give the cycle workflow's checkpoint a done exit, so the owner can mark a by-hand slice done from the TUI. Today a by-hand slice's checkpoint offers again and stop; again re-runs bin/cycle pick, which picks the same slice until its Status: line says done, and only a shell can write that line. r-2d68 asked checkpoint_7 to checkpoint_9 this way during tui-v2 07.

Behavior:
- In workflow.rb's cycle workflow, checkpoint_N offers done for every slice, by hand or not, listed first and worded: "done: you have done it; your text is the note, and wf sets its Status: to done (<note>) and picks the next slice". Keep again, reworded: "again: check its Status: again (after you set it yourself); pick the next slice if it is done". Keep build (not for a by-hand slice) and stop as they are.
- On done, the workflow runs a script step mark_N: a new bin/cycle mark, which reads wf's script input on stdin (the slice's file comes from pick's request line, "Build cycles/<cycle>/<NN-name>.md. ..."; the note is the owner's answer text from the checkpoint; find where the script input carries earlier steps' text, and pass what mark needs explicitly if it does not). It replaces the slice's Status: line with "Status: done (<note>)." (or "Status: done." when the note is empty, with the note's lines joined by spaces), commits it on the run's branch in the worktree with the message "cycles: <cycle> <NN> done (marked at checkpoint)", and exits 0. Then the workflow delivers that commit through bin/deliver, the same way and with the same rules as an iteration's delivery (behind, refused and failed handled as they are today), so the Status: lands on master; then it picks the next slice. A mark that fails (no Status: line, a slice already done, git fails) halts the run with mark's message.
- bin/cycle mark refuses a slice whose Status: does not mention the owner, so it cannot mark a slice dev was meant to build.
- Update the cycle workflow's header comment and bin/cycle's usage and header comment.

Test-first: in test/cycle_bin_test.rb, mark writes the line with a note, without a note, with a multi-line note, refuses a slice with no Status: line, one already done and one that does not wait on the owner, and commits on the branch. In the workflow tests, with fake executors: done at checkpoint_N runs mark_N then a delivery then pick_(N+1); a by-hand slice is offered done, again and stop; a failed mark halts. AT-1 to AT-8 must pass unchanged. Add a DECISIONS line. It touches the delivery gate (workflow.rb, bin/cycle); that is expected, and the owner approves it at the gate step.
REQUEST
)

exec exe/wf run fix "$request"
