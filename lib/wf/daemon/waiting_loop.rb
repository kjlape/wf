# frozen_string_literal: true

require_relative "hooks_loop"

module Wf
  class Daemon
    # While the daemon runs: the runs that wait for a workflow to be trusted
    # (Waiting), and whose workflow has been, are started (Waiting::Start), at
    # boot and every 30s, in a thread of its own. That's for code trusted
    # while no daemon ran, or by something that starts nothing itself. The
    # runs get the daemon's environment. Nothing is started while recovery is
    # bringing runs back, or a stop is under way.
    class WaitingLoop
      # daemon: its env and clock. out: the daemon's log. soon: the seconds
      # until the next look while nothing may be started.
      def initialize(daemon, out:, interval: 30, soon: 1, sleeper: HooksLoop::Sleeper.new, grace: HooksLoop::GRACE)
        @daemon = daemon
        @out = out
        @interval = interval
        @soon = soon
        @sleeper = sleeper
        @grace = grace
        @stopping = false
        @passes = 0
        @waiting = Waiting.new(daemon.env, clock: daemon.clock)
        @start = Waiting::Start.new(daemon.env, clock: daemon.clock, ask: method(:ask))
      end

      # How many looks it has taken.
      attr_reader :passes

      def start
        @thread = Thread.new { @sleeper.sleep(pass) until @stopping }
      end

      # The daemon is going down: a start under way gets the grace to finish.
      # One that doesn't is left marked `starting`, so it isn't started again.
      def stop
        @stopping = true
        @sleeper.wake
        return if @thread.nil? || @thread.join(@grace)

        @thread.kill
        @thread.join(1)
      end

      private

      # One look; the seconds until the next.
      def pass
        return @soon if halted? || !@daemon.recovery.done?

        digests.each do |digest|
          break if halted?

          @start.call(digest).each { |o| say o.to_s if o.mine && o.state != :waiting }
        end
        @failed = nil
        @interval
      rescue StandardError => e
        say "wf: waiting runs: #{Hooks.reason(e)}" if e.message != @failed
        @failed = e.message
        @interval
      ensure
        @passes += 1
      end

      # The code that some run waits for. One whose start went wrong too.
      def digests
        @waiting.requests.select { |r| r["runs"].any? { |run| Waiting.held?(run) } }.map { |r| r["digest"] }.uniq
      end

      # The start op, as a client's request is answered.
      def ask(request)
        return { "ok" => false, "error" => @daemon.stopping_error } if halted?

        Server::OPS["start_waiting"].call(@daemon, request)
      end

      # As Recovery's.
      def halted?
        @stopping || @daemon.stopping? || !@daemon.stop_request.nil? || !StopFlag.new(@daemon.env).request.nil?
      end

      def say(line) = @out.puts(line)
    end
  end
end
