# 02: a run records its mux in neutral words

Status: done (2026-12-10). Choices made while building are in DECISIONS, "Cycle multiplexers 02": notably D24's `session:` line is `wf status`'s, and `wf show`'s sessions table names the mux and the window too.

- **Depends on:** 01.
  - **Parallel with:** 04, 05, 06 (wave 1).
  - **Known touch point:** 06 also edits `lib/wf/runner.rb` (`start`). Merge this slice first.
- **Size:** M, est ~120 LOC (bottom-up ~80 × 1.5; analogue: none, team norm not established).
  - **Axis:** data variant (old and new vocabulary).
- **Files:**
  - `lib/wf/runner.rb`:
    - `workflow.bound` at `:144`;
    - `session.opened` at `:513` and `:537`;
    - `group.opened` at `:636`;
    - the read in `adopt_session` at `:532`;
    - the read in `rebuild_workspace` at `:587`;
  - `lib/wf/projection.rb` (`:269`, `:274`, `:295`, plus the projected `mux`);
  - `lib/wf/views/run.rb` (`:76`);
  - `lib/wf/clean.rb` (`open_tabs`, `:225`);
  - `lib/wf/cli.rb` (`status`, `:706`: the `session:` line D24 gives; `wf show`'s sessions table is `views/run.rb`'s);
  - `lib/wf/muxes.rb` (`of_run` reads the record first);
  - `acceptance/0*/expected_events.yml` and `expected_projection.yml`;
  - new `test/fixtures/old-herdr-log/`.

**Job:** When a run starts, its log says which multiplexer and which tmux server it used, and it names its windows and panes in neutral words. When the owner opens any run, old or new, `wf show` lists its sessions the same neutral way. Observed via `wf show <run>` on a new run, and on a fixture log written before this cycle.

## Goal

Overview D15, D24 (the show line), D3 (the record).

## Behavior

### Writers
- `workflow.bound` gets `mux: {"kind" => "<kind>"}`, plus `"socket" => <name or nil>` for tmux. It is written for every new run.
- `session.opened` writes `mux` (the kind string), `window_id` and `pane_id`, instead of `tab_id` and `pane_id`. The adopt path's copy does the same.
- `group.opened` writes `mux` and `group_id`.

### Readers take both
- The projection's session row is `{window_id:, pane_id:, status:}`, with `window_id` taken from `window_id || tab_id`.
- The group is `group_id`.
- The projection gains `mux`: the recorded `{kind, socket}`, or nil for old logs.
- `adopt_session` builds `Handle.new(window_id || tab_id, pane_id, run)`.
- `Clean#open_tabs` collects `window_id || tab_id`. For each run it builds `Handle(…, run)`, so 06's tag check works.
- `Muxes.of_run` prefers `workflow.bound`'s `mux`, then the source (01), then herdr.

### Output
- `views/run.rb`'s Session takes `window`.
- `wf show` prints `session:  dev tmux window @3 pane %7 status -` (D24). A log with no recorded mux prints `herdr`.

### AT expected files
They change from `tab_id` to `window_id`, and gain the `mux` keys, in their own commit (overview, the AT rule).

## Tests

- `test/projection_test.rb`: a new-style and an old-style log project the same session rows. `mux` is projected when recorded and nil otherwise.
- `test/show_cli_test.rb`: the neutral line for a new run and for the old fixture log.
- `test/resume_test.rb`: an old-style log's open agent tab is adopted (`window_id` from `tab_id`), and the copied `session.opened` is new-style.
- `test/clean_test.rb`: windows recorded old-style and new-style are both found.
- `test/muxes_test.rb`: `of_run` prefers the record, kind and socket, over the source.
- AT-1 to AT-12 pass with their updated expected files, and with no other change to `acceptance/`.
- `rake test` passes.

## Done when

- A new run's log has `mux` on `workflow.bound` and the neutral ids on `session.opened` and `group.opened`.
- `wf show` prints the neutral line for that run and for `test/fixtures/old-herdr-log`.
- That fixture still resumes and cleans as before.
- `rake test` passes.

## Deployment

The logs are append-only and nothing is migrated. A wf from before this slice that reads a new-style log loses the session ids, so it can't adopt or clean those windows. Slice 10's migrate note says so. Rollback: revert. Logs written meanwhile keep their extra keys.
