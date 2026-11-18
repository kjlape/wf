# frozen_string_literal: true

require "set"

module Wf
  module Views
    module_function

    # The runs some runner holds the lock for and that are running in their
    # log. runs: [[run, projection, started_at]]. Any other running run lost
    # its runner without a run.ended, and is stale.
    def live_runs(store, runs)
      live = store.live_runs
      runs.filter_map { |run, s, _| run if s.running? && live.include?(run) }.to_set
    end

    # A blocked reason as the header and `wf status` print it: a halt adds the
    # workflow's message.
    def blocked(reason, halt_message) = halt_message ? "#{reason}: #{halt_message}" : reason.to_s

    # Seconds as the largest whole unit: 45s, 4m, 2h, 3d.
    def age(seconds)
      [[86_400, "d"], [3600, "h"], [60, "m"]].each { |n, unit| return "#{seconds / n}#{unit}" if seconds >= n }
      "#{seconds}s"
    end
  end
end
