# SPIKES (herdr 0.9.5 client, 0.9.1 server, protocol 22)

## 1. Nested sessions

Herdr has two nesting mechanisms:

- **Named sessions** (`herdr --session <name>`): separate persistent servers. Commands target one with `--session`. These are isolated, not nested. They do not appear under a workspace in the side panel. They suit experiments, not layout.
- **Worktree-linked workspaces** (`herdr worktree create --workspace <src> --branch <b> --path <p> --label <l> --no-focus`): this creates a git worktree and opens it as its own workspace, linked to the source workspace. `herdr worktree list` reports `source_workspace_id` and each worktree's `open_workspace_id`. `workspace close --group` closes "the primary workspace and its linked worktree workspaces". This grouping is almost certainly what the owner saw: agents arranged under the repo's workspace in the side panel. I did not verify the side-panel rendering visually, and did not create a worktree (iteration 2 scope).

**Iteration 2 result:** implemented as the `:group` capability. `herdr worktree open --workspace <w42>` with a temp repo's worktree fails (`worktree_not_found`): `--workspace` scopes the lookup to *that* workspace's repo. `--cwd <repo root>` works for any repo. When the repo already has a workspace (the wf repo, `w42`), the new workspace is listed under it: `herdr worktree list` shows `source_workspace_id: w42` and the worktree's own `open_workspace_id`. No `--trust-repository` was needed. `worktree open` returns the new workspace with one plain shell tab (`result.tab`, `result.root_pane`), and `already_open` says whether it existed already. wf opens its role tab with `tab create --workspace <new>` (so `--env` still works) and then closes that shell tab. The side-panel rendering was still not checked by eye.

**Original fit note:** this lines up with roadmap iteration 2 (a git worktree per run). For each run, the adapter would `worktree create` a linked workspace, then open one tab per role inside it. That gives the optional `group` capability for free, and `cwd`/`WF_WORKTREE` come from the returned path. Recommended as iteration 2's shape. Without it, tabs in the caller's workspace (what iteration 1 does) are fine.

**Harness extensions:** herdr's own integrations (`herdr integration status`) are hooks and extensions installed into each harness, such as `~/.claude/hooks/herdr-agent-state.sh` and `~/.pi/agent/extensions/herdr-agent-state.ts`. They call `herdr pane report-agent --source … --agent … --state idle|working|blocked`. The smoke-test stub does the same, so a wf-specific agent can self-report status.

**⚠ Owner action:** `herdr integration status` reports `claude: outdated (v10 < v11)`, and also codex and grok. Claude's status reliability rests on that hook, so run `herdr integration install claude`.

## 2. Workspace discovery

- **Inside a herdr pane:** herdr injects `HERDR_ENV=1`, `HERDR_WORKSPACE_ID`, `HERDR_TAB_ID`, `HERDR_PANE_ID` and `HERDR_SOCKET_PATH`. The adapter uses `HERDR_WORKSPACE_ID`, so tabs open in the workspace the owner is looking at.
- **Outside herdr:** the CLI still reaches the default server socket. `herdr workspace list` returns workspaces, some with `worktree.repo_root`. The adapter matches that against `git rev-parse --show-toplevel` of the invocation dir, which is the same approach as persona-run's `herdr_workspace_for`, but with a JSON parser. With no match, it refuses with a hint. An alternative would be to create a workspace (`workspace create --cwd`), but I did not do that, because it changes the owner's layout uninvited.
- A linked worktree's own workspace has `is_linked_worktree: true` and its own `checkout_path`. Iteration 2 should match on `checkout_path`, not `repo_root`, once runs live in worktrees.

## Surprises in herdr's CLI

- **`agent prompt` and self-reported agents:** `agent prompt <pane>` refuses agents that only self-report through `report-agent`, with `agent_not_ready` ("is not an active named agent"). Naming them with `agent rename` does not help. The adapter falls back to `pane send-text` + `send-keys Enter`. For a Claude Code pane started with `pane run`, see "Live run" below.
- **`done` vs `idle`:** after a turn, status is `done` (completion not yet seen), not `idle`. Both mean ready.
- **Stale status after exit:** a self-reported agent's status stays `done` after its process exits, so status cannot be used for liveness. `pane process-info` (foreground pgid vs `shell_pid`) is the reliable liveness check, which matches persona-run's `herdr_pane_idle`.
- **A missing `--cwd` is not an error:** `herdr tab create --cwd /nonexistent` succeeds and opens the tab in `$HOME`; the response's `root_pane.cwd` says the user's home directory. This surfaced in the owner's first worktree run (r-8d84). It was invoked from the ignored `tmp/demo`, so the mapped `<worktree>/tmp/demo` did not exist. Claude started in `$HOME` and stopped at its folder-trust dialog for the home directory (herdr status `blocked`), and the run ended `no_ready`. wf now refuses both ways: the runner checks the cwd exists, and the adapter checks the reported cwd.
- **Empty output:** `pane run` prints nothing on success. Not every command returns JSON.
- **PATH:** `tab create --env PATH=…` is overwritten by shell rc files. Other variables survive.
- **Error format:** errors are JSON on stderr with exit 1 (`{"error":{"code":"pane_not_found",…}}`). Codes seen: `pane_not_found`, `agent_not_found`, `agent_not_ready`.
- **Ids:** `w42:t2`, `w42:p2`. Tab labels are free-form and duplicates are allowed, so the adapter never reads them back.
- **Version check:** `herdr status --json` exposes `server.compatible`, `endpoint_compatible` and `server_binary_stale`. The installed server is stale (0.9.1 vs client 0.9.5) but compatible, so wf warns and continues.

## Live run (r-e2d2, Claude Code v2.1.325, 2026-11-16)

The owner ran the hello-world workflow in `tmp/demo` with the request "create hello.txt containing hi". It ended `done` after one turn, with no retries and no warnings. These are the timings from the event log:

| Moment | Time after launch |
|---|---|
| `session.opened` | 0 s |
| First `idle` (ready) | 4 s |
| `turn.started` | 4 s |
| `busy` edge | 5 s |
| `step.reported` (agent) | 10 s |
| `idle` edge, `turn.ended reported`, `run.ended done` | 12 s |

What the run showed:

- **Status signals worked.** herdr recognized the `pane run`-launched Claude as an agent (`agent: claude`), even with its hook integration reported as outdated. Every lifecycle edge arrived through status, so neither the 10 s `unknown` grace nor the missed-busy latch was needed.
- **Prompt delivery: one message, so very likely `agent prompt`.** Claude's scrollback shows the whole rendered prompt as a single multi-line user message. If the text had been typed literally (the fallback), each newline would have been an Enter, and the first line would have been submitted on its own. So `agent prompt` almost certainly accepted this pane, even though it has no agent `name`. That is unlike the self-reported stub, which herdr refused as "not an active named agent". This is inferred, not proven: the adapter does not record which path it used. Making it provable would take a one-line `message` or a field on `turn.started`, which is an event-shape change, so I left it for the owner to decide.
- **Prompt rendering:** Claude renders the `## ` headings as markdown, so they show without the `#`s. The content arrived intact.
- **No permission stop.** The owner's Claude ran in auto mode, so `wf done` did not need approval. A default-mode Claude would show a permission dialog. herdr reports that as `blocked`, which wf treats as busy, so the run waits for the owner rather than failing.
- **Settle worked as designed.** The agent posted 2 s before going idle. The runner waited for the idle edge before `turn.ended`, as §9.2 specifies.
- **The tab was left open** (`w42:t7`) and is idle at the Claude prompt.

## Live two-role run (r-446a, 2026-11-17)

The owner ran iteration 4's two-role workflow (`dev` builds, `reviewer` reviews) in `tmp/demo` with a worktree. It ended `done` in 44 s, with one turn per role and no retries.

- **Two tabs in one linked workspace:** `w4P:t2` (dev) and `w4P:t3` (reviewer). Each `step.reported` was authored by its own role.
- **Timings:** each launch took about 4 s to the first idle. dev went prompt → report in 10 s and reached idle 9 s later. The reviewer went prompt → report in 13 s and reached idle 4 s later.
- **Decision A(a) worked as intended.** The reviewer's result says it "reviewed the change to hello.txt against base 2aa3497" (the `WF_BASE` commit), and repeats build's note that the change was left uncommitted, "as the build step said". It had both the base and build's summary without being told to look for them.
- **Worth watching:** the dev left its change uncommitted, and the reviewer still saw it, because both roles share the worktree. Delivery (iteration 8) will need to decide whether a step's work is committed before the next role starts.

## TUI gem spike (r-fc44, 2026-11-17)

For `cycles/archive/tui-mvp/04-gem-spike.md`. Every version and date below was read from the RubyGems API and the GitHub API on 2026-11-17, and every gem in the first table was installed and loaded on Ruby 4.0.6 (x86_64-linux). The prototypes lived in the git-ignored `tmp/spike-tui/` and are not committed.

### Candidates

| Gem | Latest release | Last commit | Ruby 4.0 | Native build | Runtime deps | License |
|---|---|---|---|---|---|---|
| `tty-reader` | 0.9.0, 2020-12-08 | 2021-07-29 | installs and runs | no | tty-cursor, tty-screen, wisper | MIT |
| `tty-cursor` | 0.7.1, 2020-01-25 | 2025-04-25 (CI only) | yes | no | none | MIT |
| `tty-screen` | 0.8.2, 2023-12-17 | 2025-04-05 (CI only) | yes | no | none | MIT |
| `tty-box` | 0.7.0, 2020-12-20 | 2021-06-06 | not tried | no | pastel, strings, tty-cursor | MIT |
| `pastel` | 0.8.0, 2020-07-04 | 2024-04-09 (README) | not tried | no | tty-color | MIT |
| `tty-prompt` | 0.23.1, 2021-04-17 | 2024-03-02 | not tried | no | pastel, tty-reader | MIT |
| `curses` | 1.7.0, 2026-08-24 | 2026-11-02 | builds | yes, C against system ncurses | none | Ruby / BSD-2 |
| `ratatui_ruby` | 1.5.2, 2026-10-12 | 2026-10-12 (pushed 10-28) | precompiled `lib/ratatui_ruby/4.0` | Rust; precompiled for x86_64-linux, arm64-darwin and Windows, for Ruby `>= 3.2, < 4.1.dev` | rb_sys (→ rake-compiler-dock), rexml | LGPL-3.0-or-later |
| `rooibos` (Elm-style, on ratatui_ruby) | 0.8.0, 2026-04-19 | 2026-04-19 | not tried | via ratatui_ruby | concurrent-ruby, concurrent-ruby-edge, ostruct, ratatui_ruby | LGPL-3.0-or-later |
| `bubbletea` (Elm-style, Charm port) | 0.1.4, 2026-03-25 | 2026-03-25 | precompiled `< 4.1.dev` | Go; precompiled | lipgloss | MIT |
| `tuile` (component framework on tty-*) | 0.17.0, 2026-09-23 | 2026-10-27 | installs | no | concurrent-ruby, logger, tty-cursor, tty-screen, unicode-display_width, zeitwerk | MIT |

Ruled out without a prototype:
- **The tty-\* widgets (`tty-prompt`, `tty-box`, `pastel`):** `tty-prompt` owns a blocking read loop, which does not fit a 1 s poll, and the tty-\* repos have had no releases since 2020–2023. For a full-screen app, only `tty-reader`, `tty-cursor` and `tty-screen` are useful.
- **`curses`:** it is maintained by ruby/, but it is a C extension that needs ncurses headers, and there is no headless screen. A test needs a real pty, and reading the screen back means writing a VT parser.
- **`bubbletea` / `charm`:** 0.1.x, with no release for 8 months, and the native Go binaries are 22 MB + 26 MB (lipgloss).
- **`rooibos`:** 13 stars, and no release since April. It adds concurrent-ruby-edge on top of ratatui_ruby. If wanted, it could be layered on later.
- **`tuile`:** active, and it ships `FakeScreen` and `testing`, but it has 3 stars, one maintainer and about 6.6k downloads. It is also the heaviest pure-Ruby option (zeitwerk, concurrent-ruby).

### Prototypes

There are two prototypes: **`ratatui_ruby`**, and **the raw tty-\* trio** (`tty-reader` + `tty-cursor` + `tty-screen`). Both drive the same gem-free `SpikeApp` (63 lines: entries, selection, mode, text, and `update(key)`, with a poll that keeps the selection on the same run). That class is what iteration 05's `Wf::Tui::App` becomes. Each prototype renders `Views::Inbox` rows as an arrow-key list, re-polls every second, and opens a multi-line text box on Enter (Enter adds a newline, Ctrl-D submits, Esc cancels). Each was smoke-run in a real pty, against the empty main-checkout inbox and a fake three-entry source, and driven by a minitest file with scripted keys.

| Need | `ratatui_ruby` | tty-\* trio |
|---|---|---|
| Lines of gem-facing code | **41** | 57 (which includes its own frame builder and change detection) |
| Multi-line text input | No textarea widget. A `Paragraph` + `frame.set_cursor_position`, with the buffer kept in the gem-free app. Bracketed paste is on by default. | No usable widget: `read_multiline` blocks and owns the loop. The same buffer is kept in the app, and the text is drawn as lines. |
| Flicker-free redraw on a 1 s poll | **Built in**: a double-buffered cell diff, never clears. About 6 s of the smoke run wrote 5.6 KB. | Only by hand: home the cursor, overwrite every cell, never clear. Unchanged frames are skipped. 33 KB for the same session (250 KB before skipping unchanged frames). It repaints whole lines, not cells. |
| **Testability** (iteration 08) | **Yes, headless.** `RatatuiRuby::TestHelper`: `with_test_terminal(w, h)`, `inject_keys(:down, :enter, "h", :ctrl_c)`, then `buffer_content` returns the rendered screen as lines. No tty is needed. It also has snapshot asserts. **Caveat:** the helper does `require "minitest/mock"`, and the repo is on minitest 6.1, which dropped it, so the tests need `minitest-mock` (5.27.0, 2025-12-18) as a dev dependency. | **Partly.** `TTY::Reader.new(input:, output:)` takes any IO, so a pipe of escape bytes drives it. There is no screen to read back, though: output is raw ANSI. Tests read the app's own pure `frame(app, w, h)` lines and trust the paint step. That works because the paint is one line of code, but it is our code under test, not the terminal. |
| Dependency weight | **Heavy**: 3 transitive gems (rb_sys, rake-compiler-dock, rexml), and a 94 MB installed precompiled gem. Any platform or Ruby without a precompiled build (including Ruby 4.1, due next month, until a release adds it) needs a Rust toolchain. The license is LGPL-3.0, which is fine as a gem dependency. | **Light**: 4 pure-Ruby gems (plus wisper), MIT, no native code. They are lightly maintained but small and stable, and ran unmodified on Ruby 4.0.6. |
| Staying in `lib/wf/tui/` | Clean: one `require "ratatui_ruby"`, with key mapping and drawing in about 40 lines. The test helper stays in `test/`. | Clean, but `lib/wf/tui/` also has to own a frame builder, escape codes and diffing, which a framework would do. |

Rough edge seen: `ratatui_ruby` raised `RangeError: can't convert negative integer to unsigned` when a `List` got `selected_index: 0` with no items, which was the real, empty inbox. Passing `nil` when the list is empty fixed it. Iteration 05 should test the empty inbox.

### Recommendation

**`ratatui_ruby` (1.5.2).** It is the only candidate that renders to a headless buffer you can inject keys into and read back, which is exactly what iteration 08 needs. It also gives flicker-free cell diffing for free.

The runner-up is the tty-\* trio. It is the pick if the owner weighs dependency weight (no native code, no Rust, MIT) above testing the real rendered screen.

## Reboot simulation (herdr 0.9.5, claude 2.1.337, pi 1.8.0, 2026-12-05)

For the daemon pitch (`pitches/daemon.md`): do herdr's agents come back after a reboot, and how does wf know when they have? Simulated in a podman container (`spikes/reboot-sim/`, since moved to `e2e/reboot-sim/` for `rake e2e:reboot`: `sim up`, `sim power-cycle`, `sim reboot`). systemd is PID 1, the user `wf` lingers, and herdr's server is a user service enabled at boot. The container's disk survives a restart and every process dies. herdr, claude and pi are the host's binaries, mounted read-only. Credentials are copied into the container's home, never the image.

**The machine.** Two fixes were needed for systemd in rootless podman on Arch. `systemd-userdbd`'s lookups fail with `ENOPKG`, so logind ignored the lingering user ("Couldn't add lingering user wf ... No such process"); masking userdbd makes lookups go straight to NSS. dbus-broker failed with the same "Package not installed" (ENOPKG), so the image uses the classic dbus-daemon units instead. `herdr server` runs headless as a plain `ExecStart=`, so a `herdr.service` user unit (`WantedBy=default.target`) starts it at boot with no terminal and no login.

**Results.**
- **Power loss** (`podman kill -s KILL`, then start), nine times: herdr was up within about 0.2 s of boot. It restored the workspace with the same tab and pane ids (`w1:p1`, `w1:p2`) and relaunched each agent into its own session: `pi --session <same file>` and `claude --resume <same id>`. Both kept their context: asked afterwards, pi said PELICAN and claude EGRET, the words from their interrupted turns. A turn cut off mid-tool is not resumed. The agent comes back idle, with the tool call shown as interrupted, so wf's resume sees an idle agent with no result and reminds it, as it already does.
- **Planned reboot** (`podman stop`: systemd shuts down in order): herdr hung up its panes, exited, and restored both agents in their sessions at boot.
- **The launch flags are not restored.** claude came back as `claude --resume <id>`, without `--model haiku --permission-mode bypassPermissions`. The model stayed haiku, apparently kept with the session, but the permission mode fell back to the default (auto). A workflow that launches agents with a permission mode gets the user's default after a restore. In a default mode that asks, herdr reports `blocked`, and wf waits for the owner.
- **A tab newer than herdr's last save is lost.** herdr saves `session.json` a few seconds after a change. A tab with pi created and power-cut within about a second was gone after boot, and its pi session was left on disk, unlinked. That is the daemon's fallback case: the recorded tab no longer exists, so the turn reopens in a new tab.

**When herdr is done restoring: the race is real, and short.** Polled as fast as `herdr` CLI calls allow after power-on, three times, with the same shape each time:

| after boot | herdr says | the pane really has |
|---|---|---|
| ~0.2 s | each agent `idle`, `state_change_seq` 0: the status from the snapshot | no agent process yet |
| ~1.0 s | unchanged | pi in its pane (once `bash` first, for one poll); claude a poll later |
| ~1.6 s | claude `unknown`/1 | claude starting |
| ~4.9 s | claude `idle`/2 | claude ready. pi never re-reports while idle and stays `idle`/0 |

So herdr's status alone can't say a pane is back: it answers with the saved status before the process exists. And wf's adopt check would lose that race: an adopted pane gets no start-up grace, so a pane showing only its shell is "not alive", and wf would open a second tab for an agent about to come back. **The rule for the daemon:** wait until herdr's server answers, then for each pane the log recorded, until its foreground process is the agent the log launched (not the shell), with a start-up grace of some seconds before calling the pane lost. Ignore `agent_status` until then. A pane missing from herdr's tab list after the grace is lost (the save-lag case). `state_change_seq > 0` is not a usable signal, since pi never re-reports while idle.

**For the daemon's service.** It should start after herdr's user service, and stop before it, so a graceful stop finishes its steps while herdr's panes are still up.

**Not covered by the simulation:** a real kernel and hardware reboot (network timing, `/tmp`), and agents other than claude and pi. That's the job of the single real-machine e2e test (on a real machine, over SSH).

## tmux spike (tmux 3.7b, 2026-12-10)

For the multiplexers pitch: how a tmux adapter does each `Adapter` operation, under the owner's decisions (one tmux session per run, a window per agent, no agent status, notify by `display-message`, `g` by `switch-client`). Every command ran against an isolated server (`tmux -L wf-spike-<n>`), never the default one. A detached client was attached through `script` in a pty to test notify and focus. Findings marked **⚠ §10.3** contradict or correct the paper mapping in wf-dev-brief §10.3.

**Server detection.**
- Binary missing: `Open3.capture3` raises `Errno::ENOENT` (the shell gives exit 127). This maps to `Adapter::Missing`.
- No socket file: exit 1, `error connecting to <socket> (No such file or directory)`.
- Socket file present but no server (stale, after a `kill -9`): exit 1, `no server running on <socket>`.
- Both cases give exit 1 for every command (`ls`, `has-session`, `display-message -p`), so tell them apart by the stderr text.
- A cheap probe: `tmux display-message -p '#{version} #{pid} #{socket_path}'`.
- **A tmux server exists only while it has a session.** Killing the last session stops it, and `start-server` on its own exits at once. So "tmux not running" is not a fault the way "herdr not running" is: `new-session -d` starts a server on demand. Only "not installed" is fatal.
- A `-L` server still reads the user's `~/.tmux.conf`. On the test machine that changed `base-index` to 1, and a plugin manager logged an error. `-f /dev/null` would skip the config, but a human would then attach to an unconfigured server.

**Per-run session.**
- Create it with `new-session -d -s <name> -c <dir> -n <window> -x 200 -y 50 -P -F '#{session_id} #{window_id} #{pane_id}'`.
- tmux 3.7b accepted every name tried, unchanged: `a.b`, `a:b`, a space, `é`, `$1`, `@1`, `%1`, `a#b` and the empty string.
- `.` and `:` are target separators, so such sessions cannot be found by name afterwards. `-t a.b` matched nothing.
- `$1` used as a name is read as an id. Name targets also prefix-match: `-t run-r` found `run-r-1a2b`. `=name` means an exact match.
- A duplicate name fails: exit 1, `duplicate session: <name>`.
- **Conclusion:** address everything by id. Names are labels only. Keep them to `[A-Za-z0-9_-]`.
- `new-session` always makes a first window with a shell, like herdr's root shell tab. Killing a session's last window kills the session, and if that was the last session, it stops the server too.

**Windows and ids.**
- Create one with `new-window -d -t '<session_id>:' -n <label> -c <dir> -e K=V ... -P -F '#{session_id} #{window_id} #{pane_id}'`, which prints `$0 @1 %1`.
- `-d` leaves the attached client's current window alone. It was checked with a client attached; without `-d` the client switches.
- Duplicate window names are allowed.
- Ids (`$n`, `@n`, `%n`) survive `rename-window` and `rename-session`. They are unique across the whole server and are not reused while it runs: after a kill, the next window was `@4`, not `@2`.
- **Ids restart from `$0 @0 %0` when the server restarts.** A stored `@5` can then name a different window.
- `-e` values are visible in the pane's shell, spaces included. The server's message log records the full `new-window` command, `-e` values and all (`show-messages`).

**cwd (LEAKS §10).**
- tmux behaves like herdr. A nonexistent or unreadable `-c` dir is **not an error**: exit 0, and the pane opens in `$HOME`. This held for both `new-window` and `new-session`.
- `#{pane_start_path}` echoes the *requested* path even when it failed, so never check it.
- `#{pane_current_path}` is the real cwd (the realpath, with symlinks resolved), and it is usually right already in the `-P -F` output at creation. On a busy machine tmux can answer before the forked shell has taken its terminal, and prints an empty path; asked again a moment later, it knows.
- The post-launch check is therefore `File.realpath(pane_current_path) == File.realpath(cwd)`, or close the window and refuse, as herdr does.
- A relative `-c` resolves against the calling process's cwd.

**PATH and how to start the agent.**
- **`-e PATH=...` is ignored:** a new pane's PATH is the calling client's PATH, whatever `-e` says. This held for both a window command and an interactive shell. Other `-e` vars arrive.
- In an interactive shell, the rc files rebuild PATH as well.
- As with herdr, the fix is `export PATH='<p>'; <command>` on the command line.
- There are two ways to start the agent:
  - **(a) The window's command:** `new-window ... '<line>'` runs it with `default-shell -c`, which is non-interactive, so no rc files are read. When the command exits, the window closes, unless `remain-on-exit` is on.
  - **(b) Typed into the window's shell**, like herdr's `pane run`: `send-keys -l '<line>'` then `send-keys Enter`, sent at once after `new-window`, with no wait. Five out of five times the command ran, because the pty buffers keys typed before the prompt. It was tested with bash and `/bin/sh`; zsh and fish are not installed here. The shell stays after the agent exits, so the window survives and the owner can look at it.

**Sending a prompt.**
- `load-buffer -b <unique> -` (the text on stdin), then `paste-buffer -p -d -b <unique> -t <pane>`, then `send-keys -t <pane> Enter`.
- The bytes the pane received (seen by a raw-mode receiver):
  - `-p` wraps the text in `ESC[200~ … ESC[201~` **only if the app has turned on bracketed paste**. Otherwise the text arrives bare.
  - By default each LF becomes CR. `-r` keeps LF.
  - Control characters are escaped with vis(3) (ESC arrives as the two characters `^[`), which keeps the text from ending the paste early. `-S` turns this off.
  - Tabs, UTF-8 and emoji, quotes, `$`, backticks and backslashes all arrive intact.
  - A trailing newline in the text becomes an extra CR inside the paste, so strip it.
- 1 MB (10,000 lines) arrived intact. The tmux calls took under 10 ms.
- `send-keys -l` (literal) sends LF as `\n`, adds no bracketed paste, and passes ESC raw. It is unsafe for multi-line prompts.
- Buffers are server-global, so use a unique name for each send. `-d` deletes the buffer after a successful paste. A paste to a missing pane fails (exit 1, `can't find pane: %999`) **and leaves the buffer behind**, so run `delete-buffer -b` in an `ensure`. A second `delete-buffer` fails with `unknown buffer: <name>`.
- Whether a real Claude Code or Pi accepts the paste followed at once by Enter, and whether -r (LF) or CR suits them better: see "Live agent check" below.

**Liveness, the equivalent of herdr's `process-info`.**
- tmux has no format for the foreground process group. These formats are available:
  - `#{pane_pid}`: the pane's first process (the shell, in way (b)).
  - `#{pane_current_command}`: the foreground process's name.
  - `#{pane_tty}`.
  - `pane_dead`, `pane_dead_status`.
- `ps -o tpgid= -p <pane_pid>` gives the tty's foreground pgid, the same number herdr reports as `foreground_process_group_id`. With the shell pid it matches herdr's `shell_pid`. The checks:
  - shell at its prompt: `tpgid == pane_pid`, and `pane_current_command` is `bash`.
  - `sleep 5` running in the shell: `tpgid != pane_pid`, and the command is `sleep`.
  - after it exits: back to `tpgid == pane_pid`.
  - a launcher (`sh -c "sleep 4; true"`): `pane_current_command` is `sh`. That is a shell name, so for herdr's `launched_group` rule (a group that holds something other than a shell), list the group's members with `ps -A -o pid=,pgid=,comm=` filtered by pgid.
- So herdr's `alive?` and `await_agent` port directly with way (b): one `display-message -p` plus one `ps` per poll.
- **⚠ §10.3:** `#{pane_dead}` with `remain-on-exit` works only for way (a), where the agent is the window's own command. It showed `dead=1 status=3` after `exit 3`. Even then:
  - `remain-on-exit` set with `set-option -p` after `new-window` races a command that exits fast. Setting it per session or globally is the alternative, and on the user's own server that changes their settings.
  - `pane_current_command` of a dead pane still names the last command.
- **⚠ §10.3:** `display-message -p -t <target>` does not check its target. A missing `%999`, `@999`, `$999` or name returns **exit 0** with the format expanded empty. So `display-message '#{pane_dead}'` on a closed pane reads as "not dead". Every existence check must use `list-panes -t` or `has-session -t`, which fail properly.

**Existence and close.**
- `has-session -t <id>` and `list-panes -t <id> -F …` accept `$`, `@` and `%` ids. On a missing target they exit 1 with `can't find session: $4`, `can't find window: @35` or `can't find pane: %35`.
- `kill-window -t @id` and `kill-session -t $id` return exit 0 the first time. A repeat exits 1 with the same `can't find …` text, so `close` treats "can't find" as already closed.
- A name freed by `kill-session` can be reused at once.

**Notify.**
- With no client attached, `display-message '<text>'` (no `-p`) returns **exit 0 and shows nothing**. So does `-c <unknown client>`. There is no error to detect, so check `list-clients` first if that matters.
- With no `-c`, tmux picks one "best" client. `-t <session>` does not choose the client: a message aimed at `-t run-b` showed on a client that was viewing `run-a`. To reach everyone, run `display-message -c <client_tty>` for each line of `list-clients -F '#{client_tty}'`.
- `-d <ms>` sets how long the message shows. `-d 0` keeps it until a key is pressed.
- The message is a one-line status-bar flash, not a desktop notification. Someone not looking at tmux misses it.
- `display-popup` fails with `no current client` when called from outside without a client. With a client, it covers the user's work, so it is not a good notifier.
- The bell (`visual-bell` is off by default) was not pursued.

**Focus.**
- Inside tmux, `$TMUX` is `<socket_path>,<server_pid>,<session_index>`, and a plain `tmux` reaches that socket. `tmux switch-client -t @<window_id>`, run from a pane, moved the calling client: exit 0, and a window id selects both the session and the window.
- From outside tmux, with no `-c`: exit 1, `no current client` when no client is attached. When one is, tmux silently picks one.
- `switch-client -c <tty> -t <id>` works from outside.
- **Socket mismatch:** from a pane on server A, `tmux -L B switch-client -t other` fails with exit 1, `no current client`. You can only switch a client attached to the same server. A TUI on one server cannot `g` to a run whose windows are on another.

**Adoption across processes.**
- A new process, even under `env -i` with only PATH, finds a window by its stored id (`list-panes -t @1`), as long as it uses the same socket. The socket (or `-L` name) must therefore be recorded with the run, or be fixed.
- After a tmux server restart, every pane and agent is gone, and the ids start again from `$0 @0 %0`. A recorded `@3` may then resolve to an unrelated window. Adoption must check more than the id, for example `#{session_name}` or a window option set at launch (`set-option -w @wf_run <run>`).
- tmux restores nothing after a reboot, unlike herdr, which reopens tabs and relaunches agents with the same ids. After a reboot every tmux run's sessions are lost: the daemon's fallback (reopen the turn in a new window) is the only path, and `RESTORE_GRACE` waiting buys nothing.
- **⚠ §10.3 (gap):** §10.3 does not mention the reboot case or id reuse.

**Which server and socket.**
- **Default socket** (`tmux` with no `-L`): it is the user's own server, so runs appear in their session list, and `switch-client` works from a TUI running inside their tmux. On the other hand, wf shares the user's `~/.tmux.conf` and options, and any global option wf sets is theirs too.
- **`$TMUX`'s socket** when inside tmux: this equals the default socket unless the user runs `-L`/`-S` servers. A daemon or systemd unit has no `$TMUX`, so a run started inside a custom-socket tmux and resumed by the daemon would need the socket path recorded.
- **A dedicated `-L wf` socket:** it is isolated, but `g`/`switch-client` from the user's tmux cannot reach it (see the socket mismatch above). The user would need `tmux -L wf attach`.
- The `-P -F` output and all ids are per server, so whichever server is used, the event should record the socket path along with the ids.

**Found while building slice 06 (tmux 3.7b).**
- `list-panes -F` prints a tab in its format as `_`, so fields are split on another character (`|`).
- A window option expands in `list-panes -F`: `#{@wf_run}` gives the tag, for a window or a pane target, in the same call as `#{pane_pid}`.
- `kill-server`, and a server exiting with its last session, leave the `-L` socket file behind in `$TMUX_TMPDIR/tmux-<uid>/`.

**Found while building slice 08 (tmux 3.7b).**
- `attach -t @<window_id>` attaches to the window's session and selects that window, so `tmux [-L <name>] attach -t @<id>` is the whole attach command; no `select-window` is needed.
- tmux refuses `attach` as nesting only when the calling tty is a pane of the server being attached to, so the attach command also works from a pane on another server.
- `switch-client` without `-c`, run with stdin a pipe (so the client has no tty to match a pane), finds the calling client through `TMUX_PANE` in its environment, with or without `-L` for the same server.

**Live agent check (2026-12-10, Claude Code 2.1.340, Pi 1.8.0).** On an isolated server (`-L wf-live-<n>`), in a throwaway directory, each agent was started by typing its command into the window's shell, as `launch` does, with no tools (`claude --tools ''`; `pi --no-tools --no-session --no-extensions --no-mcp --no-skills --no-context-files`). `send_text` then sent a two-line prompt ("The secret word is BANANA." / "Reply with the secret word reversed, in capitals, and nothing else.").
- **Paste, then Enter at once:** both agents received the two lines whole, as one prompt, and submitted it: each answered `ANANAB`.
- **CR or LF:** both work. With tmux's default (LF becomes CR inside the bracketed paste) and with `-r` (LF kept), each agent showed both lines and answered. wf keeps the default, without `-r`.
- **Settle:** pasting at once when the agent first holds the foreground (about 0.2 s after the line was typed) failed for both. Claude Code showed the prompt in its input box but never submitted it; Pi's terminal echoed the text before Pi took the terminal, and nothing was submitted. A settle of 0.3 s, 0.5 s and 1 s each worked (Claude Code 4 of 4 at 1 s). The failure is silent: the turn waits for its timeout. wf settles 1 s (`Tmux::SETTLE`) before a pane's first prompt; a cold start on a slower machine may need more.
- **Claude Code's folder trust:** in a directory it has not been told to trust, Claude Code opens with "Is this a project you created or one you trust?", whose default answer is "No, exit". A prompt pasted then, with its Enter, would choose it and end the agent. wf's agents need a trusted directory; this check accepted the dialog by hand before timing the settle.
