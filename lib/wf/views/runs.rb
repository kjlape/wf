# frozen_string_literal: true

require "time"
require_relative "../signatures"
require_relative "support"

module Wf
  module Views
    # Every run in one state directory, newest first: the TUI's runs list as a
    # pure function of what the store returns. state is the projection's,
    # except a running run no runner holds, which is stale (as in the inbox
    # and the run view), and a dismissed run, which is dismissed. age: seconds since the run's first event.
    # terminal: the run is live and the daemon does not hold it (Views.in_terminal?).
    module Runs
      Row = Struct.new(:run, :workflow, :state, :step, :age, :terminal, keyword_init: true)

      module_function

      def build(store, now:, held: nil)
        runs = store.runs.map do |run|
          events = store.events(run)
          [run, Signatures.project(events), events.first&.fetch("ts", nil).to_s]
        end
        live = Views.live_runs(store, runs)
        runs.sort_by { |run, _, ts| [ts, run] }.reverse.map do |run, s, ts|
          state = if s.running? && !live.include?(run) then :stale
                  elsif s.dismissed then :dismissed
                  else s.state
                  end
          age = ts.empty? ? 0 : [(now - Time.iso8601(ts)).to_i, 0].max
          terminal = live.include?(run) && Views.in_terminal?(store, run, held)
          Row.new(run: run, workflow: s.workflow, state: state, step: s.step, age: age, terminal: terminal)
        end
      end
    end
  end
end
