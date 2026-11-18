# AT-10: a run resumed between steps

Breadcrumb for cycle resume 01. The runner dies right after `verify`'s
result is recorded (`stop_after` in `script.yml`: the harness raises as the
matching event is appended, so no `run.ended` is written). A new runner then
resumes the same run over the same store and adapter: `run.started` with
`cause: resume`, then the open step's result is read from the log (no second
prompt, no second script run), `step.entered` into `review`, and the run goes
on live as in AT-6.

One `build` prompt in all. The resumed log has no `agent.signaled idle` or
`turn.ended` for `verify`: the runner that would have written them is gone.
