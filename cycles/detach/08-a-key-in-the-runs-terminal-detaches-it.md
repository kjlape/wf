# 08: a key in the run's terminal detaches it

Status: not started; ready to build after 02 and 07 (Q4 decided: Ctrl-\, a SIGQUIT trap).

- **Depends on:** 02, 07. **Parallel with:** 10 (wave 3).
- **Size:** S, est ~60 LOC (bottom-up ~40 × 1.5). **Axis:** entry method (the run's own terminal).
- **Files:** `lib/wf/detach_signal.rb` (02's traps gain SIGQUIT, `via: "key"`); `lib/wf/cli.rb` (`run`, `resume`: install it for a terminal runner only); `lib/wf/runner.rb` (07's hint names the key).

**Job:** When the owner is looking at a run's terminal and wants it back, pressing Ctrl-\ moves the run to the daemon as `wf detach` would, and Ctrl-C still ends the run, observed via the terminal's `wf: r-c41a detached to the daemon; this terminal is free` after Ctrl-\, and `run.ended{reason: interrupted}` after Ctrl-C as today.

## Goal

Pitch section 2's key. The runner never reads stdin today and leaves the terminal cooked (00-overview, "What is there today"). The terminal driver turns Ctrl-\ into SIGQUIT for the foreground process group, so no raw mode or reader thread is needed and the terminal stays cooked. The trap sets the same flag as 02's SIGUSR1 trap, with `via: "key"`. At the safe point the runner runs `Wf::Detach`'s daemon checks (01) in process before it lets go, so the refusals (daemon down, stopping) print in the terminal, the flag is cleared, and the run carries on.

## Behavior

- Trap SIGQUIT (Ctrl-\) in a terminal runner only (stdin a tty, not a daemon child). The handler only sets the flag; the runner acts on it at 02's and 03's safe points. It reaches only the runner's process group: scripts have their own group, agents are in herdr tabs, and the installed shim `exec`s Ruby (`lib/wf/install.rb:100`). A daemon child keeps SIGQUIT's default.
- A key pressed while a script runs: the run moves after it, and the terminal says 04's waiting line.
- A key pressed when the daemon isn't running: 01's refusal in the terminal, and the run goes on.
- Ctrl-C keeps its meaning: `Interrupt`, `run.ended{cause: error, reason: interrupted, rc: 130}`. There's a test for this.
- 07's hint becomes `wf: r-c41a started (fix); wf detach r-c41a or Ctrl-\ moves it to the daemon`.

## Tests

- `test/detach_key_test.rb`: a runner spawned on a pty (`PTY.spawn`, the `test/runner_signal_test.rb` pattern; every process signalled is one the test spawned) sent SIGQUIT records `run.detached{via: "key"}` and hands over to a daemon in a thread. With no daemon running, SIGQUIT prints 01's refusal and the run goes on. Ctrl-C (SIGINT) still ends the run `interrupted`.
- A non-tty runner (stdin `/dev/null`) doesn't trap SIGQUIT.

## Done when

Ctrl-\ moves a terminal run to the daemon, its refusals print in the terminal, Ctrl-C still ends the run, the hint names the key, and `rake test` passes.

## Deployment

Not applicable. Rollback: revert; `wf detach` from another shell still works.
