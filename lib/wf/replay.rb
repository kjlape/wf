# frozen_string_literal: true

require_relative "definition"

module Wf
  # What a resumed run's log says the workflow's Ruby already did: the recorded
  # step.entered events (never a second history), which of them the runner
  # left, and which was open when it died. Pure: it reads events and nothing
  # else.
  #
  # The k-th `step` call the block makes is answered from the k-th recorded
  # step. The last recorded step is the open one, unless the log already
  # entered done, in which case every recorded step was left.
  class Replay
    attr_reader :steps, :done, :open, :left

    def initialize(events)
      @events = events
      entered = events.select { |e| e["type"] == "step.entered" }
      @done = entered.last if entered.last&.dig("payload", "to") == DONE
      @steps = entered.reject { |e| e.equal?(@done) }
      @open = @done ? nil : @steps.last
      @left = @open ? @steps.size - 1 : @steps.size
    end

    # The recorded entry the call_index-th (0-based) call is answered by: a
    # step, the done entry after the last step, or nil when the log goes no
    # further.
    def entry(call_index) = @steps[call_index] || (call_index == @steps.size ? @done : nil)

    def name(entry) = entry.dig("payload", "to")

    # Why the call does not match the recorded entry, or nil when it does:
    # the same name, the same recorded exits, the same script marker.
    def mismatch(entry, step)
      return "the name differs" unless name(entry) == step.name

      p = entry["payload"]
      called = step.kind == :script ? nil : (step.exits == DEFAULT_EXITS ? nil : step.exits)
      return "the exits differ" unless called == p["exits"]
      return "the collaborator differs" if p.key?("script") && (p["script"] == true) != (step.kind == :script)

      nil
    end

    # The step the run left when it entered the one after step i: exit, the
    # accepted report's event id and text, and the turn, all as recorded.
    def outcome(call_index)
      following = entry(call_index + 1)
      p = following["payload"]
      report = @events.find { |e| e["id"] == p["cause_ref"] }
      { exit: p["trigger"], cause_ref: p["cause_ref"], turn: p["turn"], text_ref: report&.dig("payload", "text_ref") }
    end

    # Whether anything past the open step's entry happened: a turn or a
    # script started (and no result was accepted).
    def started?
      return false unless @open

      @events.select { |e| e["seq"] > @open["seq"] }.any? { |e| %w[turn.started script.started].include?(e["type"]) }
    end
  end
end
