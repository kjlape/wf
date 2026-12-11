# frozen_string_literal: true

require_relative "../clock"
require_relative "../daemon"
require_relative "../waiting"

module Wf
  module Tui
    # The runs that wait for a workflow to be trusted (cycle
    # trust-and-step-hooks 11): how many trusting it starts, and starting
    # them. Starting takes up to half a minute a run, so it's done in a
    # thread, and the loop asks for a notice once it's over.
    class WaitingRuns
      # start: digest -> Waiting::Start's Outcomes.
      def initialize(env, clock:, start: nil)
        @env = env
        @clock = clock
        @start = start || lambda do |digest|
          Waiting::Start.new(env, clock: clock, run_env: env.slice(*Daemon::ENV_KEYS)).call(digest)
        end
        @notices = Queue.new
        @threads = []
      end

      # How many runs trusting the code with that digest starts.
      def count(digest) = Waiting.new(@env, clock: @clock).startable(digest).size

      # Starts them, in the background.
      def start(digest)
        @threads << Thread.new do
          said = notice(@start.call(digest))
          @notices << said if said
        rescue StandardError => e
          @notices << "trusted; #{line(e.message)}"
        end
      end

      # What became of the runs a #start was for, once each; nil when none has
      # ended since, or there were no runs.
      def take = @notices.empty? ? nil : @notices.pop

      # Until every run is started or has failed: one whose starter dies
      # halfway is never started again.
      def wait = @threads.each(&:join)

      private

      def notice(outcomes)
        return if outcomes.empty?

        all = outcomes.size
        started = outcomes.select { |o| o.state == :started }
        waiting = outcomes.count { |o| o.state == :waiting }
        return "trusted; #{later(waiting)}" if waiting == all
        return "trusted; started #{all == 1 ? started[0].run : "#{all} runs"}" if started.size == all

        failed = outcomes.find { |o| %i[failed outdated].include?(o.state) }
        "trusted; started #{started.size} of #{all} runs: #{failed ? why(failed) : later(waiting)}"
      end

      def later(count) = "#{count == 1 ? "1 run starts" : "#{count} runs start"} once the daemon runs"
      def why(outcome) = outcome.state == :outdated ? Waiting::Start::CHANGED : outcome.shown(outcome.why)

      # An error's first line, with what would move the cursor spelled out.
      def line(message)
        message = message.dup.force_encoding(Encoding::UTF_8).scrub
        message.lines.first.to_s.chomp.delete_prefix("wf: ").gsub(/[\p{Cc}\p{Cf}]/) { |c| format("\\u{%X}", c.ord) }
      end
    end
  end
end
