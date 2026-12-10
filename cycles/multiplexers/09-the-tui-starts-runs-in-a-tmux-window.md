# 09: the TUI starts runs in a tmux window

Status: done (2026-12-10). Choices made while building are in DECISIONS, "Cycle multiplexers 09": notably only the host launches without a group (in the TUI's own session, untagged), and the notices take their word from `Adapter#window_word` (`window` for tmux, `tab` otherwise).

- **Depends on:** 05 (env and strings in `start_run.rb`), 08 (the host adapter).
  - **Parallel with:** none (wave 4).
- **Size:** S, est ~60 LOC (bottom-up ~40 × 1.5; analogue: daemon 12, ~60).
  - **Axis:** entry method (`n` and `y`).
- **Files:**
  - `lib/wf/tui/start_run.rb` (`call`, `resume`);
  - `lib/wf/adapters/tmux.rb` (host-mode `launch` with no group);
  - `lib/wf/tui.rb` (the notice).

**Job:** When the owner presses `n` (or Enter then `y` on a stale run) in a TUI inside tmux while no daemon is running, `wf run` or `wf resume` starts in a new window of the owner's current tmux session. That run then opens its own session for its agents, on the server its workflow chose.

Outside tmux, `n` and `y` use herdr when it answers, and otherwise show the shell command, as today.

Observed via the TUI's notice and the scripted tmux calls.

## Goal

Pitch section 5; owner decision 7 (`n` and `y`); D23. While the daemon runs, `n` and `y` go through it as before (daemon 12).

## Behavior

- In host mode with no group, `launch` targets the TUI's own session:
  1. `display-message -p -t "$TMUX_PANE" '#{session_id}'`. The target is the TUI's own pane, which exists, so `display-message` is safe here.
  2. `new-window -d -t '<session_id>:' -n '<label>' -c <cwd> -e K=V … -P -F '#{window_id} #{pane_id} #{pane_current_path}'`.
  3. The cwd check and the typed `export PATH=…; <command>`, as in 06.
- The window is untagged: it is a `wf` command, not an agent.
- The label stays `wf run <workflow>` or `wf resume <run>`.
- The notices say `window` for tmux and `tab` for herdr: `resuming r-c41a in window @12` (D24).
- Outside tmux, `StartRun` keeps today's path through the host (herdr), with 05's wording on refusal.

## Tests

- `test/tui_cli_test.rb`, with `TMUX` and `TMUX_PANE` set and a scripted tmux:
  - `n` opens `wf run …` in a new window of the TUI's session, with `StartRun::ENV_KEYS` as `-e`, minus `PATH`, which is typed;
  - `y` on a stale run does the same for `wf resume`;
  - the notice names the window.
- Without `TMUX`, the existing tests are unchanged.
- `rake test` passes.

## Done when

Inside tmux, `n` and `y` start their command in a new window of the current session (scripted tmux), and `rake test` passes. After this slice, the owner's checkpoint: one tmux run worked entirely from a TUI inside tmux.

## Deployment

It applies inside tmux only. Rollback: revert; the TUI falls back to herdr or the printed command.
