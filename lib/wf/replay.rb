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
      return "the collaborator differs" if p.key?("script") && (p["script"] == true) != step.runner_reports?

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

    # What a recovery found (cycle daemon 08): the open step, its kind as the
    # log shows it ("script", "agent", "owner"; nil when nothing in it shows
    # who works on it, or no step is open) and whether an open script step is
    # run again (its last script.started has no script.ended).
    def recovered
      return { step: nil, kind: nil, rerun: false } unless @open

      p = @open["payload"]
      after = @events.select { |e| e["seq"] > @open["seq"] }
      kind = if p["script"] == true && after.none? { |e| e["type"] == "step.escalated" }
               "script"
             elsif (role = after.reverse.find { |e| %w[turn.started session.opened].include?(e["type"]) }&.dig("payload", "role"))
               role == Projection::OWNER ? "owner" : "agent"
             end
      started = after.select { |e| e["type"] == "script.started" }.last
      rerun = kind == "script" && !started.nil? && after.none? { |e| e["type"] == "script.ended" && e["seq"] > started["seq"] }
      { step: p["to"], kind: kind, rerun: rerun }
    end

    # The tab-lost marker a resume writes on the turn it abandons.
    LOST = "tab lost while no runner ran"

    # The agent turn that was in progress in the open step, as the log has it:
    # its number, role, whether it is still open (no turn.ended), and the
    # number of the first turn of the tab it ran in (a lost tab starts the
    # series again, so only turns since then count toward no_result_retries).
    # nil when no turn started in the open step.
    def open_turn
      return unless @open

      after = @events.select { |e| e["seq"] > @open["seq"] }
      turn = after.select { |e| e["type"] == "turn.started" }.last or return
      n = turn.dig("payload", "turn")
      ended = after.any? { |e| e["type"] == "turn.ended" && e["seq"] > turn["seq"] && e.dig("payload", "turn") == n }
      lost = after.select { |e| e["type"] == "turn.ended" && e.dig("payload", "message") == LOST }.last
      { turn: n, role: turn.dig("payload", "role"), open: !ended, first: lost ? lost.dig("payload", "turn") + 1 : 1 }
    end
  end
end
