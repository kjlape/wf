# frozen_string_literal: true

module Wf
  class Daemon
    # What `status` says of herdr unless recovery is waiting for it: "up",
    # "unreachable" (installed, but its server does not answer, answers what
    # wf can't read, or takes longer than WAIT), or "not installed". The
    # probe runs in its own thread, at most one at a time, and an answer is
    # kept for TTL seconds, so the status every Client.running? sends stays
    # fast. Recovery's calls go through #observing, so its latest answer is
    # the probe's too.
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
          return @value if fresh?

          @probe = Thread.new { keep(ask) } unless @probe&.alive?
          @probe
        end
        probe.join(@wait) ? probe.value : "unreachable"
      end

      # up, keeping each of its answers as the probe's latest; what it
      # answers or raises is passed on unchanged.
      def observing(up)
        lambda do |env|
          up.call(env).tap { |ok| keep(ok ? "up" : "unreachable") }
        rescue StandardError => e
          keep(e.is_a?(Adapter::Missing) ? "not installed" : "unreachable")
          raise
        end
      end

      private

      def ask
        @up.call(@env) ? "up" : "unreachable"
      rescue Adapter::Missing
        "not installed"
      rescue StandardError
        "unreachable"
      end

      def keep(value)
        @mutex.synchronize do
          @value = value
          @at = now
        end
        value
      end

      def fresh? = @value && now - @at < @ttl
      def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end
end
