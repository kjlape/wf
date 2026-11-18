# frozen_string_literal: true

module Wf
  module Views
    module_function

    # Which run, if any, the live runner holds. runs: [[run, projection,
    # started_at]] in any order.
    #
    # The lock is per state directory and does not name its run, so while it
    # is held only the newest running run can be the live one. Any older
    # running run lost its runner without a run.ended, and is stale.
    def live_run(store, runs)
      return nil unless store.live?

      runs.select { |_, s, _| s.running? }.max_by { |run, _, ts| [ts.to_s, run] }&.first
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
