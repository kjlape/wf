# frozen_string_literal: true

module Wf
  module Views
    module_function

    # Which run, if any, the live runner holds: the run the lock names, if it
    # is running in its log. runs: [[run, projection, started_at]]. Any other
    # running run lost its runner without a run.ended, and is stale.
    def live_run(store, runs)
      live = store.live_run
      live if live && runs.any? { |run, s, _| run == live && s.running? }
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
