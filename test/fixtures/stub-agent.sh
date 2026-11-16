#!/usr/bin/env bash
# A stand-in agent for the herdr smoke test (no model). It reports its own
# lifecycle to herdr, waits for the typed prompt, posts a result through the
# real `wf done`, and then stays alive (swallowing any further input) so the
# tab remains open the way a real harness would.
set -u
report() { herdr pane report-agent --source wf-stub --agent wf-stub --state "$1" "$HERDR_PANE_ID" >/dev/null; }
report idle
IFS= read -r _first_line
report working
wf done "stub"
report idle
exec cat >/dev/null
