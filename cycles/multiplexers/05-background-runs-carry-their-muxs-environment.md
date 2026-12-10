# 05: background runs carry their mux's environment

Status: done (2026-12-10). Choices made while building are in DECISIONS, "Cycle multiplexers 05": notably `Adapter#name` is the class's name downcased, and the fake takes `unseen_hint:` from its script.

- **Depends on:** 01.
  - **Parallel with:** 02, 04, 06 (wave 1).
- **Size:** S, est ~60 LOC (bottom-up ~40 × 1.5; analogue: none, team norm not established).
  - **Axis:** entry method (the TUI, the daemon, the unit).
- **Files:**
  - `lib/wf/tui/start_run.rb` (`ENV_KEYS` at `:22`; the strings at `:55` and `:104`);
  - `lib/wf/daemon/spawner.rb` (`ENV_KEYS` at `:10`, `STARTER_ONLY` at `:15`);
  - `lib/wf/daemon/systemd.rb` (`CARRIED` at `:21`; `After=herdr.service` stays);
  - `lib/wf/executors/agent.rb` (`:113`);
  - `lib/wf/adapter.rb` (`name`, `unseen_hint`);
  - `lib/wf/adapters/herdr.rb` (its hint).

**Job:** When the owner starts a run from inside tmux, through the TUI or with `--background`, the run's tmux commands reach the server the workflow chose: the default one, or `-L <socket>`. They never reach whatever server the caller happened to be in, because the caller's `TMUX` never leaks into a daemon child. When something fails, the message names the multiplexer involved.

Observed via:
- the env a daemon child is spawned with;
- the unit's `Environment=` lines;
- the TUI's rejection text.

## Goal

Overview D12, D18 (no `$TMUX` hand-off), D24.

## Behavior

### Environment
- `Tui::StartRun::ENV_KEYS` adds `TMUX_TMPDIR`. It moves the default socket, so a background run must agree with the caller.
- `Daemon::ENV_KEYS` adds nothing for tmux: `TMUX` is never carried (D18).
- `STARTER_ONLY` adds `TMUX` and `TMUX_PANE`, so a daemon started from inside tmux doesn't pass them to its children.
- `Systemd::CARRIED` adds `TMUX_TMPDIR`.

### Strings
- `StartRun`'s two rejections take the name from the adapter's `name` (`"herdr"`, `"tmux"`):
  - `Adapter::Missing` → `<name> is not installed; start it in a shell:`;
  - any other bind error → `<name> is not running; start it in a shell:`.
  
  The command follows on the next line, as today (D24).
- The `agent_unseen` message takes its hint from `adapter.unseen_hint`. The default is nil; herdr's is today's text.
- The no-status warning (`runner.rb:347`) is 06's, because `runner.rb` is a hotspot.

## Tests

- The spawner's test (`test/daemon_background_test.rb`): a daemon whose own env has `TMUX` and `TMUX_PANE` spawns a child without them. A request's `TMUX_TMPDIR` reaches the child.
- `test/daemon_install_test.rb`: the unit carries `TMUX_TMPDIR` when it is set.
- `test/tui_cli_test.rb` or `test/tui_daemon_test.rb`: the rejection names the adapter's multiplexer, with both the missing and the not-running wording.
- `test/runner_test.rb` (`agent_unseen`): herdr's hint is unchanged, and an adapter without a hint gets none.
- `rake test` passes; AT-1 to AT-11 unchanged.

## Done when

A daemon child never inherits `TMUX` or `TMUX_PANE`, `TMUX_TMPDIR` reaches children and the unit, the messages name the multiplexer, and `rake test` passes.

## Deployment

Owners with the unit installed refresh it with `wf daemon install` (daemon D9). Slice 10's migrate note says so. Rollback: revert.
