#!/bin/sh
# Cycle UX fix A: the cycle workflow's owner checkpoint says what it asks,
# reason first, and a by-hand slice offers only again and stop.
#
# Touches bin/cycle and workflow.rb (the gate): bin/deliver refuses it, the
# run ends blocked at deliver, and the owner merges it by hand, then runs
#   exe/wf dismiss <run> "merged by hand at <sha>"
# Run it before fix B (both edit bin/cycle), and merge it before starting B.
set -eu
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"

request=$(cat <<'REQUEST'
Make the cycle workflow's owner checkpoint say what it is asking, in plain words, with its reason on the first line (the inbox and the TUI list only the first line of a prompt). In bin/cycle, pick's output on exit 2 keeps line 1 exactly as today (the request; workflow.rb sends it to dev). Then it prints: a line 'Slice NN <title> waits on you: <its Status: text>', where <title> is the slice's '# NN: ...' heading; a blank line; the slice's '## Goal' paragraph; and, when the slice has a '## The run' section, its first fenced code block, under the line 'To run it yourself:'. In workflow.rb, cycle's checkpoint_N prompt is built from that output: the 'waits on you' line first, then the goal, then the command when there is one, then one line per exit in plain words: 'build: dev builds this slice now (your text goes to dev)', 'again: you have done it and set its Status: to done; pick the next slice', 'stop: end the cycle'. When the slice's Status says it runs by hand (matches /by hand/i), the checkpoint offers only again and stop, and 'build' is not listed, since dev cannot run a check meant for the owner. Test-first in test/cycle_bin_test.rb (pick's output for a slice with and without '## The run') and test/cycle_workflow_test.rb (the prompt's first line, the exits for a by-hand slice and for one that is not). AT-1 to AT-8 must pass unchanged. Add a DECISIONS line (r-a8c4's checkpoint showed boilerplate and the Status: line twice, and the owner could not tell what it asked). bin/deliver will refuse this change because it touches the gate; that is expected, and the owner merges it by hand.
REQUEST
)

exec exe/wf run fix "$request"
