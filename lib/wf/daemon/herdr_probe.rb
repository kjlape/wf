# frozen_string_literal: true

module Wf
  class Daemon
    # What `status` says of herdr when recovery did not ask it (no run that
    # needs herdr to recover, or herdr not installed): "up", "unreachable"
    # (installed, but its server does not answer, answers what wf can't read,
    # or takes longer than WAIT), or "not installed". The probe runs in its
    # own thread, at most one at a time, and its answer is kept for TTL
    # seconds, so the status every Client.running? sends stays fast.
    class HerdrProbe
      TTL = 5
      WAIT = 1

      # up: ->(env) { bool }, raising Adapter::Missing or Adapter::Error, as
      # recovery's.
      def initialize(up, env, ttl: TTL, wait: WAIT)
        @up = up
        @env = env
        @ttl = ttl
        @wait = wait
        @mutex = Mutex.new
      end

      def state
        probe = @mutex.synchronize do
          @probe = Thread.new { ask } if stale?
          @probe
        end
        probe.join(@wait) ? probe.value : "unreachable"
      end

      private

      def stale?
        return true if @probe.nil?
        return false if @probe.alive?

        now - @at >= @ttl
      end

      # The answer's age counts from when it came.
      def ask
        @up.call(@env) ? "up" : "unreachable"
      rescue Adapter::Missing
        "not installed"
      rescue StandardError
        "unreachable"
      ensure
        @at = now
      end

      def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end
end
