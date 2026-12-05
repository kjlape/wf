# frozen_string_literal: true

require "time"
require_relative "support"

module Wf
  module Views
    # What the daemon's commands print about runs (cycle daemon, D10). Pure.
    module Daemon
      SEP = "   "

      module_function

      # One run, as `wf daemon status` (and later stop and restart) list it:
      #   <run>@<project>  <workflow>  <step>  <what it is doing>  [in a terminal]
      #   <run>@<project>  <workflow>  paused <when> by the owner (<why>)
      # state: the run's projection; events: its log (the open script and the
      # pause are read from it); held: the daemon holds the run.
      def run_line(run, state, events, now:, held: false)
        return [run, state.workflow, paused(events)].join(SEP) if state.state == :paused

        [run, state.workflow, state.step, doing(state, events, now), ("in a terminal" unless held)].compact.join(SEP)
      end

      def doing(s, events, now)
        return "waiting on the owner" if owner_turn?(s) || question?(s)
        return "agent turn (#{s.turn_role})" if s.turn_open

        script = open_script(events) or return nil
        "script (#{script["payload"]["command"]}) #{Views.age([(now - Time.iso8601(script["ts"])).to_i, 0].max)}"
      end

      def owner_turn?(s) = s.turn_open && s.principals.key?(s.turn_role) && !s.report
      def question?(s) = s.question && !s.question[:answer_ref] && !s.question[:delivered]

      # The script.started of the current step that has no script.ended yet.
      def open_script(events)
        since = events.rindex { |e| e["type"] == "step.entered" } || -1
        started = nil
        events[(since + 1)..].each do |e|
          started = e if e["type"] == "script.started"
          started = nil if e["type"] == "script.ended"
        end
        started
      end

      def paused(events)
        e = events.reverse_each.find { |x| x["type"] == "run.paused" } or return "paused"
        p = e["payload"] || {}
        at = Time.iso8601(e["ts"]).localtime.strftime("%Y-%m-%d %H:%M")
        why = " (#{p["why"]})" unless p["why"].to_s.empty?
        waiting = ", waiting on the owner" if p["waiting"]
        "paused #{at} by the owner#{why}#{waiting}"
      end
    end
  end
end
