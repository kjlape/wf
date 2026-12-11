# frozen_string_literal: true

require_relative "../clock"
require_relative "../daemon"
require_relative "../waiting"

module Wf
  module Tui
    # The runs that wait for a workflow to be trusted (cycle
    # trust-and-step-hooks 11): how many trusting it starts, and starting
    # them. Starting takes up to half a minute a run, so it's done in a
    # thread, and the loop asks for a notice once it's over. What it never
    # asked for, as the TUI ended first, #tell prints.
    class WaitingRuns
      # What became of the runs a #start was for: the bottom line's notice,
      # and the lines `wf trust` would print.
      Ended = Data.define(:notice, :out, :err)

      # start: digest -> Waiting::Start's Outcomes.
      def initialize(env, clock:, start: nil)
        @env = env
        @clock = clock
        @start = start || lambda do |digest|
          Waiting::Start.new(env, clock: clock, run_env: env.slice(*Daemon::ENV_KEYS)).call(digest)
        end
        @ended = Queue.new
        @threads = []
      end

      # How many runs trusting the code with that digest starts.
      def count(digest) = Waiting.new(@env, clock: @clock).startable(digest).size

      # Starts them, in the background.
      def start(digest)
        @threads << Thread.new do
          outcomes = @start.call(digest)
          next if outcomes.empty?

          @ended << Ended.new(notice: notice(outcomes), out: Waiting::Start.lines(outcomes), err: [])
        rescue StandardError => e
          @ended << Ended.new(notice: "trusted; #{line(e.message)}", out: [], err: [e.message])
        end
      end

      # The notice of what became of the runs a #start was for, once each; nil
      # when none has ended since, or there were no runs.
      def take = @ended.empty? ? nil : @ended.pop.notice

      # Prints what became of the runs no notice was taken for, as `wf trust`
      # does.
      def tell(out, err)
        until @ended.empty?
          ended = @ended.pop
          ended.out.each { |text| out.puts text }
          ended.err.each { |text| err.puts text }
        end
        out.flush # an exec may follow
      end

      # Until every run is started or has failed: one whose starter dies
      # halfway is never started again.
      def wait = @threads.each(&:join)

      private

      def notice(outcomes)
        all = outcomes.size
        started = outcomes.select { |o| o.state == :started }
        waiting = outcomes.select { |o| o.state == :waiting }
        return "trusted; #{later(waiting)}" if waiting.size == all
        return "trusted; started #{all == 1 ? started[0].run : "#{all} runs"}" if started.size == all

        failed = outcomes.find { |o| %i[failed outdated].include?(o.state) }
        "trusted; started #{started.size} of #{all} runs: #{failed ? why(failed) : later(waiting)}"
      end

      def later(runs)
        older = runs.any? { |o| o.why == Waiting::Start::OLDER }
        "#{runs.one? ? "1 run starts" : "#{runs.size} runs start"} once the daemon #{older ? "is restarted" : "runs"}"
      end

      def why(outcome)
        return Waiting::Start::CHANGED if outcome.state == :outdated

        "#{"one may have started: " if outcome.unsure}#{outcome.shown(outcome.why)}"
      end

      # An error's first line, with what would move the cursor spelled out.
      def line(message)
        message = message.dup.force_encoding(Encoding::UTF_8).scrub
        message.lines.first.to_s.chomp.delete_prefix("wf: ").gsub(/[\p{Cc}\p{Cf}]/) { |c| format("\\u{%X}", c.ord) }
      end
    end
  end
end
