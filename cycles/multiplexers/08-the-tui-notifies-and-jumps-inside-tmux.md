# 08: the TUI notifies and jumps inside tmux

Status: done (2026-12-10). Choices made while building are in DECISIONS, "Cycle multiplexers 08": notably the attach hint is `tmux [-L <name>] attach -t @<id>` (attaching to a window id selects it), and `n` and `y` inside tmux reject until 09.

- **Depends on:** 03 (`g` resolves the run's adapter), 06 (the tmux adapter).
  - **Parallel with:** none (wave 3; it joins lanes A and D).
- **Size:** S, est ~100 LOC (bottom-up ~65 × 1.5; analogue: tui-v2 06, herdr's notify and `g`).
  - **Axis:** entry method (the TUI inside tmux).
- **Files:**
  - `lib/wf/adapters/tmux.rb` (`notify`, `focus`, `:notify`, the host mode);
  - `lib/wf/muxes.rb` (`host(env)`);
  - `lib/wf/cli.rb` (`tui_adapter` at `:595` becomes the host adapter);
  - `lib/wf/tui.rb` (`focus` may return a notice: the attach hint).

**Job:** When the owner runs the TUI inside tmux, every attached client shows a tmux message for each new waiting, asked or blocked entry. When they press `g` on a tmux run's agent, their client switches to that agent's window. If the TUI is outside tmux, or on another tmux server than the run, `g` shows the command that attaches to it.

Observed via the scripted tmux calls in tests, and the owner's checkpoint after 09.

## Goal

Pitch section 5; owner decision 7; overview D23, D26.

## Behavior

### The host (`Muxes.host(env)`, D23)
- With `TMUX` set, the host is a tmux adapter in host mode. It keeps `TMUX` and `TMUX_PANE` in its calls, so it talks to the TUI's own server and knows the calling client (spike: inside tmux, a plain `tmux` reaches `$TMUX`'s socket).
- Otherwise the host is herdr, as today.
- `CLI#tui_adapter` builds the host. The `Notifier` uses it when it has `:notify`.

### tmux `notify(title:, body:)` (D26)
- For each line of `list-clients -F '#{client_tty}'`: `display-message -c <tty> -d <ms> '<title>: <body>'`, as one line.
- No client attached: nothing happens, and nothing is reported. `display-message` to no client exits 0 and shows nothing (spike).
- Capabilities add `:notify`.

### tmux `focus(handle)`
`g` resolves the run's adapter (03), which uses the run's recorded socket (D18).
1. If `window_exists?(handle)` is false (missing, or a tag mismatch, D25), the notice is `<role>'s window is closed`.
2. If the TUI is inside tmux and on the same server as the run: `switch-client -t <window_id>`, run with the TUI's `TMUX` and `TMUX_PANE` in the environment, so tmux finds the calling client. A window id selects both the session and the window (spike).
   - "The same server" means `$TMUX`'s first comma-separated field equals the run's server `#{socket_path}` (`display-message -p '#{socket_path}'` on the run's socket; a socket path, not a target, so it is safe).
3. Otherwise, the notice is the attach hint: `tmux [-L <socket>] attach -t <session_id> \; select-window -t <window_id>`.
   - Probe whether `attach -t <window_id>` alone selects the window; if it does, use the shorter form.
   - Switching from one server to another fails with `no current client` (spike), which is why the hint is used there.
- herdr's `focus` still answers nil.

## Tests

- `test/tmux_adapter_test.rb`:
  - `notify` sends one `display-message -c` per listed client, and nothing with no client;
  - `focus` on the same server runs `switch-client -t @id` with `TMUX` kept;
  - `focus` on another server, or outside tmux, answers the attach hint and runs nothing;
  - a tag mismatch gives the closed notice.
- `test/tui_herdr_test.rb`, or a new `test/tui_mux_test.rb`:
  - with `TMUX` set, the host is tmux and a new entry notifies through it;
  - without it, herdr, as now;
  - `g` shows the hint as the notice.
- `rake test` passes.

## Done when

With a scripted tmux, a new inbox entry notifies every attached client and none when nobody is attached. `g` switches the client on the same server and shows the attach command otherwise. A herdr TUI is unchanged. `rake test` passes.

## Deployment

It changes behavior only when the TUI runs inside tmux. Rollback: revert.
