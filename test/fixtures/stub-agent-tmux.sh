#!/usr/bin/env bash
# A stand-in agent for the tmux smoke test (no model). tmux reports no agent
# status, so it only waits for the pasted prompt, posts a result through the
# real `wf done`, and then stays alive (swallowing any further input) so the
# window remains open the way a real harness would.
set -u
IFS= read -r _first_line
wf done "stub"
exec cat >/dev/null
