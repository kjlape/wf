# 03: open script and owner steps

Status: done. An open script step runs again, an open owner step goes on waiting, an open question is delivered; 01's refusal for a started step is gone. Choices as built, including what a second `bin/deliver` does, are in DECISIONS (cycle resume 03).

## Goal

A runner that dies while the tests run, or while the owner is being asked, is resumed like one that died in an agent turn. The owner answers the question that was open when the runner died, and is not asked a second time. After this iteration, `wf resume` refuses only on grounds of state (live, ended, untrusted, wrong repo, wrong key), never because of which step was open.

## Behavior

- **An open script step** (`script.started` with no `script.ended`, or `script.ended` with no `step.reported`) runs again from the start, with the pins recorded at run start (decision E). The runner says `step <name>: the runner died while <command> ran; running it again`. A `script.ended` whose `step.reported` was written is a finished step, which 01 already answers.
  - Before building this: read `bin/deliver` and `test/deliver_test.rb` for what a second `bin/deliver` does on a branch it already merged. If it is not a clean `0` or `behind:`, stop and `wf ask` the owner (decision E's fallback: end `blocked`, `script_interrupted`). Do not change `bin/`.
- **An open owner step** (its `turn.started{role: owner}` recorded, no accepted owner report): `Executors::Human#call` goes on waiting without a second `turn.started`, so the inbox entry and its prompt stay the same. An answer accepted before the runner died is taken at once. An answer given while it was stale was refused (`lib/wf/actions/answer.rb:57`), so the owner answers again after the resume. The refusal already says the run is not live, and now the inbox shows it as `waiting` again.
- **An open `wf ask` question:** nothing new. The adopted agent's `watch_turn` reads the open question from the projection, and an answer given after the resume is delivered as now. An answer given while stale was refused, as above.
- 01's refusal for a started step is removed.
- DECISIONS records E as built, and what a second `bin/deliver` does.

## Tests

- `test/resume_test.rb`:
  - stopped after `script.started`: on resume a second `script.started` and `script.ended`, one `step.reported`, and the pins are the recorded ones (a pinned file edited before the resume is refused, `script.refused`, as at run start);
  - stopped while the owner step waits: on resume no second owner `turn.started`; a signed `wf answer` after the resume moves the run on;
  - stopped while an agent's question waits: on resume, `wf reply` delivers it once (`question.delivered`), and the turn goes on.
- `test/resume_cli_test.rb`: no refusal names an open step any more.
- AT-1 to AT-11 pass unchanged.

## Done when

A run stopped during a script step or an owner step resumes and finishes with no step done twice except the interrupted script, the open question is delivered, and `rake test` passes.
