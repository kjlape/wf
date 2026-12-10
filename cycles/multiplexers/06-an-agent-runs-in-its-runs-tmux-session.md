# 06: an agent runs in its run's tmux session

Status: done (2026-12-10). Choices made while building are in DECISIONS, "Cycle multiplexers 06": notably `Adapter#group_each_run?`, `send_text` waiting for the foreground before every prompt, and a launch without a group refused (07 must give a resumed run without a worktree its session). The live agent check ran with the owner's approval (SPIKES.md, tmux) and kept CR and the 1 s settle.

- **Depends on:** 01.
  - **Parallel with:** 02, 04, 05 (wave 1).
  - **Known touch point:** `lib/wf/runner.rb` (`start`, and the warning at `:347`). 02 edits other methods; let 02 merge first and rebase.
- **Size:** M, est ~195 LOC (bottom-up ~130 × 1.5; analogue: `lib/wf/adapters/herdr.rb`, ~200 lines for the same operations).
  - **Axis:** operation (run an agent; resume is 07, the TUI 08 and 09).
  - If the build runs over 200, split off the first-window reuse (D21) as a follow-on slice, with windows-only first.
- **Files:**
  - new `lib/wf/adapters/tmux.rb`, `test/tmux_adapter_test.rb`, `test/tmux_smoke_test.rb`;
  - `lib/wf/muxes.rb` (one registry line);
  - `lib/wf/runner.rb` (`start`: a group for runs without a worktree; the no-status warning, D24);
  - `Rakefile` (`smoke:tmux`, kept out of `rake test`).

**Job:** When the owner runs a workflow declaring `mux :tmux`, the run opens its own tmux session on the chosen server. Each agent starts in a window of it: the session's first window for the first agent, a new window for each later one. The agent gets its prompt, and the run moves on when the agent posts, with no herdr installed. Observed via `tmux ls` showing `wf-<project>-<run>`, `wf show`, and the smoke test on an isolated server.

## Goal

Pitch section 1. Overview D1, D2, D16, D18, D20, D21, D22, D25, D27.

The facts are from SPIKES.md, "tmux spike (tmux 3.7b, 2026-12-10)". Where this slice says "probe", the spike did not settle it: check it on an isolated `-L` server before relying on it.

## Behavior

### Construction
- `Adapters::Tmux.new(env:, invocation_dir:, socket: nil, bin: "tmux", shell:, sleep:, now:)`.
- Every call is `tmux [-L <socket>] …`, run with `TMUX` and `TMUX_PANE` removed from its environment (D18).
- The shell is injectable, like herdr's. On `Errno::ENOENT` it raises `Adapter::Missing`, `tmux: tmux not found on PATH`.
- A failed command raises `CommandError`, carrying the exit status and stderr.

### Capabilities, `name`, `health`, `bind!`
- `capabilities` is `[:group]`: no `:status` (D1), no `:restore` (D10). 08 adds `:notify`.
- `name` is `"tmux"`.
- `health`:
  - `tmux -V` → `installed (<version>)`;
  - `Missing` → `not installed`.
- `bind!` runs `tmux -V`. It returns no warnings and starts no server. A server exists only while it has a session, and `new-session` starts one (spike).

### `group(path:, repo:, label:)`
- Runs `new-session -d -s <name> -c <path> -x 200 -y 50 -P -F '#{session_id} #{window_id} #{pane_id} #{pane_current_path}'`.
- The name is `wf-<project>-<run>` with every character outside `[A-Za-z0-9_-]` replaced by `_` (D16). The project comes from the env the adapter was built with (`WF_PROJECT`, else the invocation directory's basename; the builder may add an explicit `project:` argument and record that in DECISIONS). The run is `label`.
- On `duplicate session: <name>`, it raises `Adapter::Error` naming the session.
- It returns the session id (`$n`) and keeps the initial window's and pane's ids for the first launch (D21).

### `launch(command:, env:, cwd:, label:, group:)`
**The first launch into a group** reuses the initial window (D21):
1. `rename-window -t <window_id> <label>`.
2. Type the line into the window's shell: `cd '<cwd>' && export K='v' …; export PATH='<p>'; <command>`. `new-session` ran before this agent's env was known.
3. Probe whether `#{pane_current_path}` follows the `cd` soon enough for the cwd check. If not, check `File.directory?` before typing; the runner already checks the cwd exists (LEAKS 10).

**Every other launch**, and a launch with no group:
1. `new-window -d -t '<session_id>:' -n <label> -c <cwd> -e K=V … -P -F '#{session_id} #{window_id} #{pane_id} #{pane_current_path}'`.
   - `PATH` is left out, because `-e PATH` is ignored (spike).
   - `-d` keeps an attached client where it is.
2. Then type `export PATH='<p>'; <command>`.

**The cwd check.**
- If `File.realpath(pane_current_path)` is not `File.realpath(cwd)`, close the window and refuse: `tmux: opened the window in <actual> instead of <cwd>; the agent was not started`.
- A missing `-c` falls back to `$HOME` with exit 0 (spike). Never check `#{pane_start_path}`.

**Typing** is `send-keys -t <pane_id> -l '<line>'`, then `send-keys -t <pane_id> Enter`. It is sent at once: the pty buffers it until the prompt (spike: 5 of 5). The shell stays when the agent exits (D22). Never set `remain-on-exit`.

**Tag and handle.**
- Tag the window: `set-option -w -t <window_id> @wf_run <run>`, with the run from `env["WF_RUN"]` (D25).
- Return `Handle(window_id, pane_id, run)`.

### `send_text(handle, text)` (D27)
1. Wait, at most the start timeout, until the pane has a non-shell foreground process (the `alive?` check below), then settle. Default 1 s, a constant, tuned by the live agent check.
2. Strip trailing newlines.
3. Load the text into a uniquely named buffer: `load-buffer -b wf-<pane>-<n> -` (text on stdin).
4. `paste-buffer -p -d -b <name> -t <pane_id>`.
5. `send-keys -t <pane_id> Enter`.
6. `delete-buffer -b <name>` in an `ensure`. A failed paste leaves the buffer behind; "unknown buffer" afterwards is fine.

Whether to add `-r` (keep LF; the default turns LF into CR) is decided by the live agent check. Start without it.

### `alive?(handle)`
- `list-panes -t <pane_id> -F '#{pane_pid} #{pane_current_command}'`, which fails properly on a missing pane. Never use `display-message -p -t`, which exits 0 with empty output for a missing target (spike, ⚠ §10.3).
- Then `ps -o tpgid= -p <pane_pid>`:
  - the agent runs when `tpgid != pane_pid`;
  - for a launcher whose foreground command is a shell name, list the group's members (`ps -A -o pid=,pgid=,comm=` filtered by the tpgid). That is herdr's `launched_group` rule.
- Reuse `Adapters::Herdr.agent_name` and `SHELLS`. Move them to the base adapter if both need them, and note it in DECISIONS.
- Before the agent is first seen running, the pane counts as alive, as herdr's does.

### `close(handle)`
- If the tag doesn't match `handle.run` (when given), it does nothing: the window is someone else's (D25).
- Otherwise `kill-window -t <window_id>`. `can't find window` means already closed (spike).
- Killing a session's last window ends the session, and the server too if it was the last.

### `window_exists?(handle)`
- `list-panes -t <window_id> -F '#{@wf_run}'`. Probe whether a window option expands in `list-panes -F`; otherwise use `show-options -w -v -t <window_id> @wf_run`.
- It answers true only when the window exists and its tag equals `handle.run` (when given).

### Registry and runner
- `Muxes::KINDS[:tmux] = Adapters::Tmux`.
- `Runner#start`: when the adapter wants a group for every run (D20; tmux yes, herdr no; a capability or a flag, the builder's choice, in DECISIONS) and the run has no worktree, it calls `group(path: invocation_dir, repo: nil, label: run)`, records `group.opened`, and uses that group for the workspace.
- The no-status warning becomes `tmux reports no agent status, so turns end only by a result or turn_timeout …` (D24, from `adapter.name`).

## Tests

- `test/tmux_adapter_test.rb` (a ScriptedShell, as in `test/herdr_adapter_test.rb:8`):
  - `bind!` and `health` with and without tmux;
  - `group` runs `new-session` with the sanitized name and returns `$id`; a duplicate is refused;
  - the first `launch` renames the initial window and types `cd`, the exports and the command;
  - the second `launch` uses `new-window -d -e` (without `PATH`) and types the `PATH` export;
  - every window is tagged;
  - a cwd mismatch closes the window and refuses;
  - `send_text` waits for the foreground, strips trailing newlines, loads and pastes a unique buffer with `-p -d`, sends Enter, and deletes the buffer even when the paste fails; it gives up at the timeout;
  - `alive?`: shell at the prompt, agent in the foreground, a launcher, a missing pane;
  - `close`: a tag mismatch does nothing; `can't find` is fine;
  - `window_exists?`: a missing window, a tag mismatch, a match;
  - every call runs without `TMUX` in its environment, and with `-L <socket>` when a socket is given.
- `test/runner_test.rb`: a run without a worktree, with a test adapter that wants a group, records `group.opened` and launches in it. herdr is unchanged (AT-1 to AT-11).
- `test/tmux_smoke_test.rb`, run by `rake smoke:tmux` and not by `rake test`, skips without `tmux`:
  - each test gets its own `-L wf-smoke-<n>` server, with `TMUX` unset, killed in teardown;
  - a stub agent (a script that reads one line and calls `wf post`, as `test/herdr_smoke_test.rb:23` does) runs a one-step `mux :tmux, socket: "wf-smoke-<n>"` workflow to `done`;
  - a two-role run has one session with exactly two windows and no stray shell window.
- `rake test` passes.

## Done when

1. `rake smoke:tmux` passes on a machine with tmux, running a `mux :tmux` workflow to `done` with no herdr, with one session per run and one window per role.
2. `rake test` passes.
3. **Live agent check (the owner runs or approves; builders do not run it).** On an isolated server, run a one-step `mux :tmux` workflow with a real Claude Code and then a real Pi, and record in SPIKES.md:
   - whether a multi-line prompt pasted with `paste-buffer -p` and followed at once by Enter is received whole and submitted;
   - whether the agent wants CR (the default) or LF (`-r`);
   - whether D27's settle time is enough.
   
   Adjust `send_text` if the check says so.

## Deployment

Opt-in: only workflows that declare `mux :tmux` reach it. Removal until 03: `tmux [-L <socket>] kill-session -t <id>`, then `wf clean`. Rollback: revert. A tmux run left half-way is stale; `wf clean --force` ends it.
