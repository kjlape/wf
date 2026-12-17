# 04: the daemon reports and waits on each mux

Status: done (2026-12-10). Choices made while building are in DECISIONS, "Cycle multiplexers 04": notably probes answer health strings (`mux_health:`, `herdr_up:` kept), and a kind with no adapter yet reads `not built` and is never waited on.

- **Depends on:** 01 (the registry, `health`, `:restore`, `Muxes.of_run` from the bound source).
  - **Parallel with:** 02, 05, 06 (wave 1).
  - It does not need 02: `of_run` reads the bound source now and the record once 02 lands.
- **Size:** M, est ~150 LOC (bottom-up ~100 × 1.5; analogue: daemon 08, ~170 estimated).
  - **Axis:** business rule (which multiplexer to wait for).
- **Files:**
  - `lib/wf/daemon.rb`:
    - the `herdr_*` kwargs become `mux_*`, with `herdr_up:` kept as an alias;
    - `#herdr` becomes `#muxes`, with `#herdr` kept;
  - `lib/wf/daemon/herdr_probe.rb` → `lib/wf/daemon/mux_probe.rb`;
  - `lib/wf/daemon/recovery.rb`;
  - `lib/wf/daemon/ops/status.rb`;
  - `lib/wf/daemon/commands/status.rb`;
  - `test/test_helper.rb` (`WfTestNoHerdr`: no multiplexer answers).

**Job:** When the owner asks `wf daemon status`, they see one line per multiplexer. When the daemon recovers after a crash, each run waits only for the multiplexer it uses: tmux and agentless runs resume at once, and herdr runs wait for herdr's server as before. Observed via:
- `wf daemon status`;
- its JSON;
- the order of recovery in the daemon's log.

## Goal

Overview D6, D10, D19.

## Behavior

### Probes
- `MuxProbe` is `HerdrProbe` renamed, with the same TTL, wait and `observing`.
- There is one probe per registered kind, each calling `Muxes.build(kind, env:, invocation_dir: Dir.pwd).health`.
- Tests inject `mux_health: { herdr: ->(env) {…}, tmux: ->(env) {…} }`. The old `herdr_up:` sets herdr's, mapping true and false to `"up"` and `"unreachable"`.

### Status
- The `status` op answers `"muxes" => { "herdr" => "up", "tmux" => "installed (3.7b)" }`, every registered kind. `"herdr"` is kept, equal to `muxes["herdr"]`.
- `wf daemon status` prints one line per kind, in registry order:
  ```
  herdr     up
  tmux      installed (3.7b)
  ```
  The tmux line says `not installed` when tmux is absent (D19).

### Recovery
- `needs_herdr?` becomes `mux_for(entry)`:
  - nil when the workflow has no agent (`Bundle#calls?(:agent)`, as now);
  - otherwise `Muxes.of_run(store, run)`.
- Candidates are grouped:
  - agentless runs and runs whose multiplexer lacks `:restore` (tmux) recover first, at once;
  - then, for each kind with `:restore` (herdr), the runs wait for that kind as today, then recover.
- `HERDR_WAIT` becomes `MUX_WAIT` (300 s). The wait state is kept per kind, and `waiting` shows on that kind's line.
- The `herdr:` prefix check becomes the run's kind followed by a colon. herdr's behavior is unchanged. A tmux run is never held for tmux.

### Test helper
`WfTestNoHerdr` makes every kind `"not installed"` unless the test injects its own.

## Tests

- `test/daemon_test.rb`: `status` has `muxes` with every kind, and `herdr` equals `muxes.herdr`.
- `test/daemon_cli_test.rb`: one line per kind, with D19's wording.
- `test/daemon_recovery_test.rb`: the existing herdr cases are unchanged. In addition:
  - a run whose bound source says `mux :tmux` (with a test kind registered, without `:restore`) is resumed while herdr's probe stays `waiting`;
  - a herdr run in the same registry still waits;
  - a kind that isn't built is resumed and refused with `run.not_resumed`.
- `rake test` passes.

## Done when

`wf daemon status` prints a line per multiplexer, and its JSON has both `muxes` and `herdr`. A tmux run is recovered without waiting for herdr while a herdr run still waits, and `rake test` passes.

## Deployment

The JSON is a superset, so older TUIs keep reading `herdr`. Rollback: revert.
