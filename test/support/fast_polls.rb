# frozen_string_literal: true

# The daemon's real-time polls wait on Kernel#sleep, not the clock: a launch
# looks for its child's run.started every 0.1 s (Children::POLL), and
# `wf daemon start` for the daemon's answer every 0.1 s. A child boots in
# about that long, so each launch and start waited a poll more than it
# needed. In tests each of those sleeps lasts at most 10 ms; deadlines are
# unchanged. test_helper applies it, as does the wf-daemon-child fixture to
# the daemon it runs.
module FastPolls
  MAX = 0.01

  def sleep(seconds) = Kernel.sleep([seconds, MAX].min)
end

Wf::Daemon::Children.prepend(FastPolls)
Wf::Daemon::Command::Context.prepend(FastPolls)
