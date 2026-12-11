# 10: the docs say how to run wf on tmux

Status: done (2026-12-10). Choices made while building are in DECISIONS, "Cycle multiplexers 10": notably the wf-migrate draft waited in `cycles/multiplexers/wf-migrate-0.6.0.md` until `VERSION` was bumped (the migrate test refuses a step past it); Release 0.6.0 moved it to `skill/wf-migrate/0.6.0.md`, and mise pins no tmux. The release offer is the owner's to answer.

- **Depends on:** 02, 03, 04, 05, 06, 07, 08, 09.
- **Size:** docs, plus a toolchain pin.
  - **Axis:** none.
- **Files:**
  - `README.md`;
  - `LEAKS.md`: items 8 and 10, plus a new item for the interface's growth (`health`, `:restore`, `window_exists?(handle)`, `focus(handle)`, `Handle#run`);
  - `DECISIONS.md` (line 25, the `mux :tmux` stub rules, now superseded);
  - `skill/wf-onboard/SKILL.md` (the multiplexer choice; the herdr-only agent-status wording at lines 34 and 84);
  - `skill/wf-migrate/<next version>.md` (draft);
  - `mise.toml` and `mise.lock`, if mise can pin tmux;
  - `wf-dev-brief.md` §10.3: point to the built adapter and to the spike's ⚠ §10.3 corrections (no `#{pane_dead}`, no `remain-on-exit`).

**Job:** When someone who works in tmux reads the README, or onboards a project with wf-onboard, they learn three things:
- they can declare `mux :tmux` (optionally `socket:`);
- what they give up: no agent status, so turns end on the result or a timeout, and no restore after a reboot;
- how the TUI behaves inside tmux.

Observed via the README's multiplexer section and the onboard skill's question.

## Goal

The pitch, all sections, and AGENTS.md's release rules.

## Behavior

### README
- The opening line: agents run in herdr tabs or tmux windows.
- A "Multiplexers" section:
  - `mux :herdr` (the default), `mux :tmux`, `mux :tmux, socket: "name"`;
  - one session per run, named `wf-<project>-<run>`;
  - what each multiplexer gives: status, restore, notifications;
  - each run keeps its own multiplexer and server.
- The TUI paragraphs: `g`, `n`, `y` and notifications inside tmux.
- `wf daemon status`'s multiplexer lines.
- `rake smoke:tmux`.
- The neutral `wf show` line.

### Skills
- **wf-onboard** asks which multiplexer the project uses, and on tmux recommends `limits turn_timeout:`.
- **The wf-migrate draft** covers:
  - `mux :tmux, session:` is gone (D17);
  - `socket:` is new;
  - the new log fields: an older wf can't adopt or clean windows recorded with them;
  - run `wf daemon install` again to carry `TMUX_TMPDIR`.

  The version is the owner's call (AGENTS.md).

### mise
- If mise can install tmux on the owner's platforms (`mise registry`, `mise ls-remote tmux`), pin 3.7b, the version the spike used, and run `mise lock`.
- Otherwise, the README says the smoke test uses the system tmux. CI runs only `rake test` and is unaffected.

### Release
Offer the owner a release, naming the proposed version and what it ships. Do not tag.

## Tests

- `test/skill_test.rb` passes. If it checks the format of migrate notes, the draft follows it.
- `rake test` passes.

## Done when

- README, LEAKS, DECISIONS and both skills describe tmux as built.
- The migrate draft exists.
- The owner has been offered a release.

## Deployment

Docs only.
