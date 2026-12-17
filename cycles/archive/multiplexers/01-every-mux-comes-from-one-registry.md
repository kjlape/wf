# 01: every mux comes from one registry

Status: done (2026-12-10). Choices made while building are in DECISIONS, "Cycle multiplexers 01": notably `Muxes::KINDS` lists `tmux: nil` until 06, and `Handle#run` is not filled yet.

- **Depends on:** none.
  - **Parallel with:** none (wave 0). Every later slice builds on its names.
- **Size:** M, est ~150 LOC (bottom-up ~100 × 1.5; analogue: none, team norm not established).
  - **Axis:** none (the seam; a dev-actor slice).
- **Files:**
  - new `lib/wf/muxes.rb`;
  - `lib/wf/adapter.rb`, `lib/wf/adapters/herdr.rb`, `lib/wf/adapters/fake.rb`;
  - `lib/wf/bundle.rb` (`mux_call`);
  - `lib/wf/dsl.rb` (`mux`, `:198`);
  - `lib/wf/cli.rb` (`adapter_for` only);
  - `lib/wf/daemon.rb` (the default probe line only);
  - `lib/wf.rb` (require);
  - renamed call sites in `lib/wf/runner.rb`, `lib/wf/clean.rb`, `lib/wf/tui.rb`, `lib/wf/tui/start_run.rb`, `lib/wf/cli.rb`;
  - tests that use the renamed names.

**Job:** When a developer adds a multiplexer, they write one adapter class and register it in one place, and the CLI builds it for a workflow that declares it. When a workflow author writes `mux :tmux, socket: "work"`, it loads. When they write `mux :tmux, session: "x"`, they get a clear error.

Observed via:
- a test that registers a fake kind and gets it from `CLI#adapter_for`;
- the DSL tests;
- `mux :tmux` now failing at bind with the registry's "not built yet" message (until 06).

## Goal

Overview D9, D10, D11, D17, D18 (the DSL half). This is the refactor seam: nothing changes for herdr runs.

## Behavior

### `Wf::Muxes` (`lib/wf/muxes.rb`)
- `KINDS` is `{herdr: Adapters::Herdr}`. Slice 06 adds tmux.
- `.build(kind, env:, invocation_dir:, options: {})`:
  - It passes `socket:` from options to the adapter's constructor.
  - An unknown or unregistered kind raises `Adapter::Error`, `wf: mux :<kind> is not built yet (known: …)`. `CLI#adapter_for` adds the workflow's location.
- `.of_run(store, run)` returns `{kind:, socket:}`, from:
  1. the bound source's `mux` call, via `Bundle#mux_call`: the receiverless `mux` call's first symbol argument and its literal `socket:` string, read with Prism as `calls?` does and never evaluated;
  2. otherwise `{kind: :herdr, socket: nil}`.

  Slice 02 puts `workflow.bound`'s record first. A log or source that can't be read is herdr (today's assumption).

### DSL (`lib/wf/dsl.rb:198`)
- `mux :tmux` accepts only `socket:`, a non-empty string of `[A-Za-z0-9_-]`. That keeps it safe as a `-L` name and in a file path; any other value is refused, naming the rule.
- `session:` is refused: `mux :tmux: session: is gone; each run gets its own tmux session (see wf-migrate)`. The final text follows D24's style.
- `mux :herdr` takes no options, as today.
- A test asserts that `MUX_KINDS` equals the registry's kinds.

### `Wf::Adapter`
- `Handle = Struct.new(:window_id, :pane_id, :run)`. `run` defaults to nil.
- `window_exists?(handle)` replaces `tab_exists?(tab_id)`. `focus(handle)` replaces `focus(tab_id)`.
- `health` answers a status-line string. The base default is `"up"`.
- The capability list documents `:restore` (D10). Comments say "window", not "tab".

### `Adapters::Herdr`
- `health` wraps today's `server_up?`:
  - `Adapter::Missing` → `"not installed"`;
  - `false` or `Adapter::Error` → `"unreachable"`;
  - `true` → `"up"`.
- `server_up?` stays.
- Capabilities add `:restore`.
- It ignores `socket:` and `Handle#run`.

### `Adapters::Fake`
Renamed handle fields. The YAML keys stay as they are (no AT change).

### `CLI#adapter_for(mux)`
`Muxes.build(mux.kind, env: @env, invocation_dir: @cwd, options: mux.options)`. Its error at bind is reported as today's line was, naming `mux.location`.

### `Daemon#initialize`
The default `herdr_up` goes through `Muxes.build(:herdr, …).health == "up"`, raising `Adapter::Missing` on `"not installed"`, so `HerdrProbe` and recovery behave exactly as now. Slice 04 replaces this with per-kind probes.

### Renames
`handle.tab_id` → `window_id` in:
- `runner.rb` (`session_for` and `adopt_session`; the payloads still write `tab_id:` until 02);
- `clean.rb`;
- `tui.rb` (`focus` builds a handle from the session row);
- `tui/start_run.rb`.

## Tests

- `test/muxes_test.rb`:
  - `build(:herdr)` is a herdr adapter;
  - `build(:nope)` raises, naming the known kinds;
  - a kind registered in the test (and removed in teardown) is what `CLI#adapter_for` returns;
  - `of_run` reads `mux :tmux, socket: "work"` from a bound source without evaluating it, so a source whose evaluation would raise still answers;
  - `of_run` answers herdr when there is no `mux` call;
  - the DSL's kinds and the registry's agree.
- `test/dsl_test.rb`:
  - `mux :tmux` and `mux :tmux, socket: "work"` load;
  - `socket: "a b"` and `session: "x"` are refused with their messages;
  - the existing `session:` test (`test/dsl_test.rb:115`) is replaced.
- `test/herdr_adapter_test.rb`: `health` for running, not running, unreadable and missing; `:restore` is among the capabilities.
- Existing tests that name `tab_id` or `tab_exists?` are updated mechanically. AT-1 to AT-11 pass unchanged.
- `rake test` passes.

## Done when

- `rake test` is green with the renames.
- `test/muxes_test.rb` shows a kind registered in one place reaching `CLI#adapter_for`.
- `grep -rn "Adapters::Herdr.new" lib` finds only `lib/wf/muxes.rb`, apart from `tui_adapter` and `clean_adapter` (slices 03 and 08).

## Deployment

The `session:` refusal is a workflow-visible change. No working workflow can use it today (`mux :tmux` is refused at bind), and slice 10's wf-migrate note covers it. Rollback: revert.
