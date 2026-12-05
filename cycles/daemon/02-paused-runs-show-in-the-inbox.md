# 02: paused runs show in the inbox

Status: done (branch `daemon-02`).

- **Depends on:** none. **Parallel with:** 01, 03, 04 (wave 0).
- **Size:** S, est ~110 LOC (bottom-up ~75 × 1.5). **Axis:** data variant (new event types, read side only).
- **Files:** `lib/wf/projection.rb`, `lib/wf/views/inbox.rb`, `lib/wf/views/run.rb`, `lib/wf/views/runs.rb`, `lib/wf/tui/frame.rb` (the entry's head and detail lines only, `frame.rb:290`–`:316`).

**Job:** When a run's log says it was paused, recovered or not resumed, the owner sees it as paused (with when and why) or with the reason it wasn't resumed, never as stale, observed via `wf inbox`, `wf show <run>` and the TUI's inbox.

## Goal

The read side of overview D4, before anything writes the events, so the writers (06, 08, 11) are built against views that already show what they write, and so the projection learns the new types once (an unknown type is an anomaly today, `lib/wf/projection.rb:321`).

## Behavior

- **Projection** (pure, D4): `run.paused` → `state :paused`, `s.paused = {at: ts, by:, why:, stop:, waiting:, seq:}`, and the open turn stays as it is (an owner step paused in place still has its turn open, and its question stays open). `run.started` also clears `paused` and `not_resumed`. `run.resumed` and `run.recovered` change nothing (kept for the views below). `run.not_resumed` → `s.not_resumed = {cause:, reason:, at:}`. New `State` fields default nil, so `to_h` is unchanged.
- **Inbox** (`Views::Inbox`): kind `:paused` for `state == :paused`, ordered with the others by run start; fields `paused_at`, `why`, `waiting`. Plain text:
  `paused   r-5be1  review  2026-12-04 08:58 by the owner (maintenance); wf daemon resume r-5be1` and, with `waiting`, `paused   r-91c0  approve  ... (waiting on the owner); wf daemon resume r-91c0`. A `stale` or `paused` entry with `not_resumed` gets a detail line `not resumed: <reason>`.
- **Run view** (`Views::Run`): header state `paused` with `paused <when> by the owner (<why>)`; `recovered <when>` and `resumed <when> by the owner` rows among the steps' event tail where the view already lists `run.started`; `not resumed: <reason>` under a stale or paused header. `wf status` prints `state: paused` from the projection with no change to `cli.rb`.
- **Runs list** (`Views::Runs`): state `paused`.
- **TUI frame**: the paused entry's head (`paused   <run>  <step>`) and detail (`<when> by the owner (<why>)`) lines, as stale's are drawn. Enter on it does nothing new yet (13).
- **Not paused by anything yet:** no code writes these events in this slice; tests use hand-written logs.

## Tests

- `test/projection_test.rb`: a log ending `run.paused` folds to `:paused` with the payload; `run.started{cause: resume}` after it folds to `:running` with `paused` nil; `run.resumed`, `run.recovered`, `run.not_resumed` are not anomalies; an AT log folds exactly as before.
- `test/inbox_test.rb`: a paused run is a `paused` entry, not `stale`, with when and why; `waiting: "owner"` says so; a stale run with `run.not_resumed` shows the reason.
- `test/run_view_test.rb`, `test/runs_view_test.rb`: header and list state `paused`; `not resumed:` line.
- `test/tui_app_test.rb` (frame): a paused entry renders its two lines at 80 and 40 columns.
- `rake test` passes; AT-1 to AT-11 unchanged.

## Done when

A hand-written log ending in `run.paused{by: owner, why: "maintenance"}` appears in `wf inbox` as `paused ... by the owner (maintenance); wf daemon resume <run>`, in `wf show` with state `paused`, and nowhere as stale; and `rake test` passes.

## Decisions (made while building)

- **Times are local.** `Views::Inbox.paused_text(at, why, waiting)` prints `ts` as local `%Y-%m-%d %H:%M`, formatted at render time; the inbox, the run view's header and the TUI's detail all use it. Without `why` the parenthesis is left out; with any `waiting` (`"owner"` or `"question"`) it adds `(waiting on the owner)`, as D4 says.
- **Entry fields.** A paused `Inbox::Entry` reuses `waiting` for the payload's `"owner"`/`"question"`/nil (a waiting entry's seconds are a different kind's); new fields `paused_at`, `why`, `not_resumed` (the reason string). `wf inbox` puts `not resumed: <reason>` on its own indented line; the TUI's one-row entry appends `; not resumed: <reason>` to its detail.
- **`recovered` and `resumed` rows.** The run view lists `run.started` only in its event tail, so `run.resumed` and `run.recovered` show there as they are (`run.resumed  runner  by=owner paused_seq=7`, `run.recovered  runner  by=daemon step=... rerun=...`); no new step rows. The header's `resumed: N×` still counts `run.started{cause: resume}`.
- **`not resumed:`** sits right under the `state:` line of the run view's header, for any run whose projection has `not_resumed` (it is cleared by the next `run.started`).
- **A step paused in place stays `open`** in the run view's step rows (the outcome rule was `running?` only). A boundary pause leaves the finished step's exit as its outcome, as before.
- **`wf status`** prints `state: paused` only (no when/why): `cli.rb` is unchanged, as the slice says; D4's `state: paused <when> ...` holds for `wf show`.
- **Tests:** the frame tests are in `test/tui_frame_test.rb` (where the inbox frame is tested), not `test/tui_app_test.rb`. `in_utc` was added to `WfTestHelpers` in `test/test_helper.rb` for fixed expectations.
- Small choices are recorded here rather than in DECISIONS, to keep the wave's parallel branches from colliding there.

## Deployment

Not applicable: read side only; no event is written until 06.
