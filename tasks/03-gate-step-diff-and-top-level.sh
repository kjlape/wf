#!/bin/sh
# Fix the two gaps left by 00 (gate changes approved from the TUI):
#   1. when a branch edits bin/deliver itself, the runner's pin check refuses
#      it before bin/deliver runs, so the gate step shows no diff;
#   2. deliver_gate runs "#{ctx.invocation_dir}/bin/deliver", which does not
#      exist when wf run was started from a subdirectory of the repo.
#
# Touches workflow.rb and adds bin/gate-diff (the gate), but leaves
# bin/deliver alone, so this run's own gate step gets bin/deliver's refusal
# with the diff. It stops at the gate step: read the diff in the TUI and
# answer merge. Then trust the new workflow.rb (the merge prints the command).
set -eu
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"

request=$(cat <<'REQUEST'
Close two gaps in the owner's gate step (workflow.rb's gate / gate_N, added at 278d9fb).

1. The gate step must always show the gate diff. When a branch edits bin/deliver itself, the runner refuses the pinned script ('wf: not run: bin/deliver ... changed since the run started') before bin/deliver runs, so the owner's prompt says 'read it before you merge' and has nothing to read. Add bin/gate-diff: it prints git diff --no-color master...HEAD -- :/workflow.rb :/bin/ from its cwd (the run's worktree), cut at 200 lines with the same '[diff cut at 200 lines; the full diff: ...]' note bin/deliver prints, and 'no gate change' when the diff is empty; exit 0. In workflow.rb, declare script :gate_diff with a callable run: that resolves the main checkout's bin/gate-diff (master's, trusted, not pinned), as deliver_gate does. When a delivery is refused with 'wf: not run:', run step :gate_diff (gate_diff_N in cycle) first and put the refusal line and its output in the gate step's prompt. A 'not delivered: the change touches the delivery gate' refusal already carries the diff and needs no extra step. Do not change bin/deliver in this change; a later change can make it call bin/gate-diff.

2. deliver_gate and gate_diff must find the main checkout from any directory. Today deliver_gate's run: is "#{ctx.invocation_dir}/bin/deliver --gate", and invocation_dir is wherever wf run was started, which may be a subdirectory of the repo. Resolve the main checkout's top level instead: either add the repo's top level to the runner's LaunchContext (lib/wf/runner.rb, for example repo_root:, set from the repo bind already finds, nil without a worktree) and use it in workflow.rb, or have the lambda shell out to git -C <invocation_dir> rev-parse --show-toplevel. Prefer the LaunchContext field; quote the path for /bin/sh, since script commands run through /bin/sh -c.

Test-first: test/cycle_workflow_test.rb with the stub scripts: a 'wf: not run:' refusal runs gate_diff before gate, and the gate prompt contains the refusal line and gate_diff's output; a gate-touching refusal does not run gate_diff; the same for cycle's gate_N and gate_diff_N. A test for bin/gate-diff (a gate change, no gate change, more than 200 lines). A runner test that the launch context's repo root is the repository's top level when wf run starts in a subdirectory, and that deliver_gate's resolved command uses it. AT-1 to AT-8 must pass unchanged. Update the workflow.rb header comment, README's delivery section, AUTO-DELIVER.md, and add a DECISIONS line. This change touches the delivery gate; that is expected, and the owner approves it at the gate step.
REQUEST
)

exec exe/wf run fix "$request"
