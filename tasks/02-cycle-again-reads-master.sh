#!/bin/sh
# Cycle UX fix B: pick counts a slice as done when its Status: says done in
# the run's worktree or on master, so `again` works after the owner sets a
# by-hand slice's Status: on master.
#
# Touches the gate (bin/cycle). With 00 merged, the run stops at its gate
# step: read the diff in the TUI and answer merge. Without 00, it ends
# blocked at deliver and the owner merges it by hand.
# Start it after 00 is merged and 01 is delivered (both edit bin/cycle).
set -eu
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"

request=$(cat <<'REQUEST'
In bin/cycle, make pick count a slice as done when its Status: says done either in the run's worktree (where pick runs today) or on master (read with git show master:<path>; when that fails, for example outside a repository or with no master, use the worktree alone). Today the owner sets a by-hand slice's Status: on master, answers again at the checkpoint, and pick, which reads only the run's worktree, picks the same slice again; r-40a8 asked checkpoint_1 to checkpoint_3 this way. Update pick's header comment, which says it reads the Status: lines only where it runs. Test-first in test/cycle_bin_test.rb: a slice done on master but not in the worktree is skipped; one done in the worktree only is skipped as today; with no master, pick uses the worktree as today. AT-1 to AT-8 must pass unchanged. Add a DECISIONS line. It touches the delivery gate; that is expected, and the owner approves it at the gate step (or merges it by hand).
REQUEST
)

exec exe/wf run fix "$request"
