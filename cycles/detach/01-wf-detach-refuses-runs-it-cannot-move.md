# 01: wf detach refuses runs it cannot move

Status: done (2026-12-10, branch `detach-01`). `rake test`: 1171 runs, 0 failures.

- **Depends on:** none. **Parallel with:** 09 (wave 0).
- **Size:** S, est ~95 LOC (bottom-up ~65 × 1.5). **Axis:** business rule (which runs may move).
- **Files:** new `lib/wf/detach.rb` (`Wf::Detach`: resolve the run, check it, answer with a line); `lib/wf/cli.rb` (`when "detach"` in `#call`, one USAGE line: the docs for `wf detach` in `CLI::USAGE` land here; the README is slice 10's).

**Job:** When the owner runs `wf detach <run>` on a run that can't move (no daemon, already in the daemon, stale, ended), they're told why and how to go on, and the run carries on exactly where it is, observed via the pitch's refusal lines and a log with no new events.

## Goal

The entry point every later slice reuses (the CLI, the terminal key in 08, the TUI in 10), with the pitch's section 5 refusals. A live terminal run gets no handover yet. That's 02. Until then, `wf detach` on a runner that advertises detach says it isn't built (`wf: detaching a live run is not built yet`, removed by 02). No runner advertises it before 02, so in practice every live terminal run gets the older-wf refusal until then.

## Behavior

- **Run ids resolve as `wf resume` resolves them:** a plain id is this project's run, `<run>@<project>` goes through `Resume.target` (`lib/wf/resume.rb:45`). `wf show`'s `CLI#resolve_run` (`lib/wf/cli.rb:442`) gives the same answer for an id given explicitly. Unlike `wf show`, `wf detach` with no id is a usage error (exit 64): it must name the run.
- **Refusals, each exit 1, nothing written** (the pitch's wording):
  - ended: `wf: r-5be1 has ended`;
  - stale (running, nobody holds the lock, `Store#live?` false): `wf: r-91c0 is stale (no runner holds it); wf resume r-91c0 --background`;
  - already in the daemon (a live run in the daemon's registry, read through the status op's `held` or `Daemon::Registry#all`, `lib/wf/daemon/ops/status.rb`): `wf: r-7a2e is already in the daemon`;
  - the daemon is not running (`Daemon::Client.running?`, `lib/wf/daemon/client.rb:17`): `wf: the daemon is not running; wf daemon start (or wf daemon install), then wf detach r-c41a`.
- **Refusals the pitch's No Gos imply** (Q7's approved wording, each exit 1, nothing written):
  - paused (`run.paused`, state `:paused`): `wf: r-x is paused; wf resume r-x --background`;
  - another host (the latest `run.started.host` isn't `Socket.gethostname`): `wf: r-x is held by a runner on <host>; detach it there`;
  - another user (the lock-file pid's `/proc/<pid>` owner isn't this uid): `wf: r-x is held by another user's runner`;
  - a runner that doesn't advertise detach (the lock file is `<pid> <run>` with no third field `detach`, Q1): `wf: r-x's runner is from wf <ver>, before detach; it can't be detached`, `<ver>` from the latest `run.started.runner_version`. `wf detach` never signals such a runner: SIGUSR1 would kill it;
  - the daemon stopping (the status op's `stopping`): `wf: the daemon is stopping; try again once it's running`.
- **Order (Q6):** the run's own state first (ended, stale, paused, already in the daemon, another host, another user, older wf), then the daemon's (not running, stopping).
- The id is echoed as the owner typed it, as in the pitch's examples.

## Tests

- `test/detach_test.rb`: one test per refusal on a hand-built log (the `test/run_view_test.rb` style) and a held lock file written by the test (with or without the `detach` field). The ended, stale and paused cases need no daemon. The "already in the daemon" case uses a registry entry under a temp `XDG_STATE_HOME`. The "daemon not running" case uses an empty one. Each checks the line, exit 1, and that the log is byte-identical afterwards.
- A live run with no daemon running and a runner without the `detach` field gets the older-wf line, not "daemon not running" (the order).
- A qualified `r-x@other` resolves through a noted second root.
- `wf detach` with no id prints usage and exits 64.

## Done when

`wf detach` prints each refusal above in the decided order and exits 1 with the log unchanged, never signals a process, resolves plain and qualified ids, appears in `wf help` (USAGE), and `rake test` passes.

## Deployment

Not applicable: a new command that writes nothing. Rollback: revert.
