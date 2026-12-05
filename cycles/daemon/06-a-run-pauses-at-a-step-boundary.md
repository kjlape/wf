# 06: a run pauses at a step boundary

Status: done.

- **Depends on:** 02 (the projection knows `run.paused`). **Parallel with:** 05, 07 (wave 1).
- **Size:** M, est ~150 LOC (bottom-up ~100 × 1.5). **Axis:** workflow step (the runner's step loop).
- **Files:** new `lib/wf/daemon/stop_flag.rb`; `lib/wf/runner.rb` (`initialize`, `start`, `resume`, `perform_live`, `conclude`, a `Pause` class), `lib/wf/executors/human.rb` (the poll loop), `lib/wf/executors/agent.rb` (`watch_turn`), `lib/wf/resume.rb` (`prepare`), `lib/wf/cli.rb` (the two `Runner.new` calls pass `stop_check:`).

**Job:** When a stop has been requested, a run in a terminal finishes its current step, records a pause with when and why, and frees its terminal, and `wf resume` carries it on from the next step, observed via `wf: run r-x paused (kernel update); wf daemon resume r-x`, exit 75, and the log's `run.paused` then `run.resumed`.

## Goal

The step boundary is the unit of pause (pitch, Rabbit Holes). This is the part every runner shares, terminal or daemon child, so `wf daemon stop` (09) only has to write the request and watch (overview D4, D5, D12).

## Behavior

- **`Daemon::StopFlag.new(env)`**: `#request` → `{id, why, at, by, boot_id}` or nil (absent, unreadable, or another boot's); `#write!(why:, id: nil)` → the request (id `s-<4 hex>` when not given), written atomically; `#clear!`; `.boot_id` from `/proc/sys/kernel/random/boot_id` ("" without it, which matches ""). Injectable root for tests.
- **`Runner.new(stop_check: nil)`**: nil never stops. `CLI#run` and `CLI#resume` pass `Daemon::StopFlag.new(@env)`.
- **Nothing new starts:** `Runner#start` (before `bind`) and `Runner#resume` (before `rebuild`) raise `Runner::Error`, `wf: wf is stopping (<why>); nothing new starts until wf daemon start`, when a request is set. No event is written (`@run` isn't set yet, `lib/wf/runner.rb:105`).
- **At the boundary:** `perform_live` checks before `cap!`; a request raises `Runner::Pause.new(request, waiting: nil)`. `Pause < Exception`, like `Halt` (`lib/wf/runner.rb:35`), so the workflow's Ruby can't rescue it. Replay (`replay_left`) and `perform_open` don't check: nothing new starts there.
- **In place, waiting on the owner:** `Executors::Human#call`'s loop checks after each poll that found no report: `Pause(waiting: "owner")`. `Executors::Agent#watch_turn` checks while `waiting_question` is open and unanswered: `Pause(waiting: "question")`. A question answered but not yet delivered is delivered first (it's the step's own work).
- **`conclude`** rescues `Pause`: appends `run.paused{by: "owner", why:, stop: <id>, waiting:}`, says `run <run> paused (<why>); wf daemon resume <run>`, returns 75. No `run.ended`. The lock is released as the process leaves `Store#hold`.
- **`Resume.prepare`** accepts `state == :paused` as it accepts a stale run; the refusal text for other states names both: `only a stale or paused run can be resumed`.
- **`Runner#resume`** on a paused run appends `run.resumed{by: "owner", paused_seq:}` before `run.started{cause: "resume"}` and says `run <run> resumed after its pause (<why>)`. Replay then answers every recorded step; a boundary pause's finished step is answered by `perform_open` from its accepted report (`lib/wf/runner.rb:197`); an in-place pause's open owner turn is waited on again with no new prompt, and an open question still reaches its agent (cycle resume 03's paths).
- A stale run (no pause) resumes exactly as today: no `run.resumed`.

## Tests

- `test/pause_test.rb` (the acceptance harness, fake adapter and clock, a `StopFlag` on a temp root):
  - a request set while a script step runs: the step's `script.ended` and `step.reported` are recorded, then `run.paused{waiting: nil}`, no `step.entered` for the next step, no `run.ended`, rc 75; the lock is free; the projection is `:paused`;
  - set during an agent's turn: the turn ends with its result, then the pause;
  - set while an owner step waits: `run.paused{waiting: "owner"}` with the turn still open; after `clear!` and a resume, no second `turn.started`, the owner's answer is taken, the run goes on;
  - set while the agent's question is open: `waiting: "question"`; on resume the answer is delivered and the turn goes on;
  - a run paused at a boundary, resumed: `run.resumed{paused_seq}` then `run.started{cause: resume}`, then `step.entered` for the step after the pause; the run ends `done`;
  - `Runner#start` with a request set: refused, no events, no run dir;
  - another boot's request is ignored.
- `test/resume_test.rb`: `Resume.prepare` takes a paused run; refuses an ended one with the new text.
- `test/stop_flag_test.rb`: write, read, clear, boot id mismatch, unreadable file.
- AT-1 to AT-11 pass unchanged (`stop_check` is nil in `AcceptanceRun`).

## Done when

With a stop requested, a terminal `wf run` finishes its running step, appends `run.paused`, prints the paused line and exits 75 with its lock free; `wf resume` on it appends `run.resumed` and goes on from the next step to `done`; an owner step pauses in place and resumes waiting; and `rake test` passes.

## Decisions (made while building)

- **The stop file's path is spelled in `Daemon::StopFlag` for now.** `StopFlag.new(env, dir: nil, boot_id: nil, clock: Clock.new)`: `dir` defaults to `Project.state_home(env)/daemon`, D2's `<d>`, so `#path` is `<d>/stop.json`. Slice 01's `Daemon::Paths` was not merged when this was built; at merge, the default should come from `Paths`. `boot_id:` and `clock:` are injectable for tests.
- **`#request` returns a symbol-keyed hash** `{id:, why:, at:, by:, boot_id:}`. A file that isn't JSON, isn't a JSON object, or can't be read is no request, as is another boot's. `at` is ISO 8601 UTC. `write!` creates `<d>` with mode 0700 and writes through a temp file and a rename.
- **The interface a runner reads is just `#request`.** `Runner.new(stop_check:)` takes anything that answers it. `Runner#pause_if_stopping!(waiting: nil)` is public so the executors can call it. `Runner::PAUSED_RC` is 75.
- **Without a `why`, the lines leave the parenthesis out:** `run r-x paused; wf daemon resume r-x`, `wf is stopping; nothing new starts ...`, `resumed after its pause`.
- **A refused `wf run` leaves an empty claimed run dir.** `Runner#start` refuses before any event, but `CLI#run` claims the run (`Store#claim_run` makes `runs/<id>/` and its lock) before it calls `start`. The refusal leaves only that dir and its lock, as any other refusal in `start` (`bind`) does today; no log exists, so no view shows it. Checking before the claim would have meant changing `CLI#run` beyond its `Runner.new` call. The test for "no run dir" calls `Runner#start` directly.
- **`Runner#resume`'s order:** the stop check, then the projection: a run that is `running?` (stale) or `:paused` is taken, and anything else is refused as before. For a paused run it appends `run.resumed{by, paused_seq}` and says `resumed after its pause (<why>)`, then `run.started{cause: resume}` and the usual `resumed: workflow ...` line.
- **In place, the stop check comes after the step's own checks.** In `Executors::Human`, it runs after each poll that found no report. In `Executors::Agent#watch_turn`, it runs only while the open question has no `answer_ref`, after the report and alive checks, so a report or an exited harness wins over the pause.
- **`enter(DONE)` is not a boundary.** A request set during the last step lets the run end `done` (tested).
- **Where the tests are:** the `Resume.prepare` tests are in `test/resume_cli_test.rb`, where the existing refusal test is, rather than `test/resume_test.rb`. They cover a paused run resumed through `wf resume`, a stop request refusing the resume, and the new refusal text. `test/project_cli_test.rb` checks that `CLI#run` reads the flag under `XDG_STATE_HOME`. `AcceptanceRun` (`test/support/acceptance.rb`) gains `stop_check` (nil by default, passed to both runners), `log` (the runners' lines) and `resume_again`. Its block now runs just before the runner is built, rather than just after, so it can set `stop_check`. The ATs are unchanged and pass.
- **CLI tests and the owner's state:** every test that drives `wf run` or `wf resume` through the CLI sets `XDG_STATE_HOME` (or `HOME`) to a temp dir. `test/herdr_smoke_test.rb` (`rake smoke`, skipped without herdr) runs the real `exe/wf` with the owner's env, as it already does for trust. It only reads the flag.

## Deployment

Not applicable: nothing writes a stop request until 09, and a runner without one behaves as today. Rollback: revert; a log with `run.paused` still folds (02).
