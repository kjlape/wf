# frozen_string_literal: true

module Wf
  class Daemon
    # What `status` says of one multiplexer unless recovery is waiting for
    # it: its health (Adapter#health; herdr's "up", "unreachable" or "not
    # installed", tmux's "installed (<version>)" or "not installed"), or
    # "unreachable" when it takes longer than WAIT. The probe runs in its own
    # thread, at most one at a time, and an answer is kept for TTL seconds,
    # so the status every Client.running? sends stays fast. Recovery's calls
    # go through #observing, so its latest answer is the probe's too.
    class MuxProbe
      TTL = 5
      WAIT = 1

      # health: ->(env) { String }; one raising Adapter::Missing is "not
      # installed", any other error "unreachable".
      def initialize(health, env, ttl: TTL, wait: WAIT)
        @health = health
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

      # health, keeping each of its answers as the probe's latest; what it
      # answers or raises is passed on unchanged.
      def observing(health)
        lambda do |env|
          health.call(env).tap { |said| keep(said) }
        rescue StandardError => e
          keep(MuxProbe.said(e))
          raise
        end
      end

      # What an error from a health probe says.
      def self.said(error) = error.is_a?(Adapter::Missing) ? "not installed" : "unreachable"

      private

      def ask
        @health.call(@env)
      rescue StandardError => e
        MuxProbe.said(e)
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
