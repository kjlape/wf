# 08: a key in the run's terminal detaches it

Status: not started; waits on the owner's Q4 (the key and how the terminal reads it), 00-overview.md.

- **Depends on:** 02, 07. **Parallel with:** 10 (wave 3).
- **Size:** S, est ~60 LOC under Q4 A (a trapped signal), ~90 under Q4 B (a cbreak reader thread) (bottom-up ~40 / ~60 × 1.5). **Axis:** entry method (the run's own terminal).
- **Files:** new `lib/wf/detach_key.rb` (the key's setup and teardown); `lib/wf/cli.rb` (`run`, `resume`: install it around the hold for a terminal runner only); `lib/wf/runner.rb` (07's hint names the key).

**Job:** When the owner is looking at a run's terminal and wants it back, pressing `[[OWNER Q4]]` moves the run to the daemon as `wf detach` would, and Ctrl-C still ends the run, observed via the terminal's `wf: r-c41a detached to the daemon; this terminal is free` after the key, and `run.ended{reason: interrupted}` after Ctrl-C as today.

## Goal

Pitch section 2's key. The runner never reads stdin today and leaves the terminal cooked (00-overview, "What is there today"). The key makes the same request 02 reads, with `via: "key"`, through `Wf::Detach` (01) in process, so the refusals (daemon down, stopping) print in the terminal and the run carries on.

## Behavior

- `[[OWNER Q4]]`. Recommended A: trap SIGQUIT (Ctrl-\) in a terminal runner only (stdin a tty, not a daemon child). The handler only sets the request. Under B: a reader thread on `$stdin.raw(intr: true)` (probed: ISIG and CRLF output kept), restored in an `ensure`, started only for a foreground tty (`$stdin.tty?` and the process group owns the terminal).
- A key pressed while a script runs: the run moves after it, and the terminal says 04's waiting line.
- A key pressed when the daemon isn't running: 01's refusal in the terminal, and the run goes on.
- Ctrl-C keeps its meaning: `Interrupt`, `run.ended{cause: error, reason: interrupted, rc: 130}`. There's a test for this.
- 07's hint becomes `wf: r-c41a started (fix); wf detach r-c41a or [[OWNER Q4]] moves it to the daemon` `[[OWNER Q4]]` (wording).

## Tests

- `test/detach_key_test.rb`: under A, a spawned runner (the `test/runner_signal_test.rb` pattern; every process signalled is one the test spawned) sent SIGQUIT writes the request and hands over to a daemon in a thread. Under B, a runner in a `PTY.spawn` gets the key written to the pty. Either way, Ctrl-C (SIGINT, or `\x03` into the pty) still ends the run `interrupted`, and the terminal mode is restored after.
- A non-tty runner (stdin `/dev/null`) installs nothing.

## Done when

The key moves a terminal run to the daemon, its refusals print in the terminal, Ctrl-C still ends the run, the hint names the key, and `rake test` passes.

## Deployment

Not applicable. Rollback: revert; `wf detach` from another shell still works.
