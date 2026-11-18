# frozen_string_literal: true

require_relative "definition"

module Wf
  # fold(events) -> State. Pure: no IO, no clock, no workflow definition.
  #
  # Authority: only runner-authored events change step or run state. An
  # agent-authored step.reported is accepted only when it names the current
  # step, a turn is open, the author's role is the open turn's role, the exit
  # is one the step offers (step.entered.exits, default done and blocked), and
  # no result was accepted for the turn yet. Every other agent-authored event
  # is inert and recorded as an anomaly.
  #
  # An owner-authored step.reported follows the same rule (its role is
  # "owner"), and must also be in verified: the seqs whose signature checks
  # against the run's bound owner key (Signatures.verified, which needs
  # OpenSSL and so stays outside the fold).
  #
  # Runner events are unsigned. A runner step.reported (a script step's
  # result) is accepted only in a step that step.entered marked script: true
  # and only while no turn is open; a step marked script: false (an agent or
  # a human step) never takes one. Only the first principal.bound per role
  # binds; later ones are anomalies. Logs recorded before the marker have no
  # script key; in such a step, a runner script.started for the step, before
  # any turn opened in it, makes it a script step, so old logs project as
  # they did when recorded.
  module Projection
    State = Struct.new(:run, :workflow, :state, :step, :turns, :result, :blocked_reason, :sessions, :anomalies,
                       :turn, :turn_open, :report, :worktree, :group, :completed, :turn_role, :exits,
                     :principals, :script_step, :halt_message, :entered, :dismissed, keyword_init: true) do
      # worktree appears only for runs that have one, so the iteration-1 shape
      # is unchanged for runs without it.
      def to_h
        h = {
          state: state, step: step, turns: turns, result: result, blocked_reason: blocked_reason,
          sessions: sessions.transform_values(&:dup), anomalies: anomalies.map(&:dup)
        }
        h[:worktree] = worktree.dup if worktree
        h
      end

      def running? = state == :running
    end

    AGENT_AUTHOR = %r{\Aagent:(?<run>[^/]+)/(?<role>.+)\z}
    RUNNER = "runner"
    # Blocked reasons whose run.ended carries a message the views show: a
    # halt from the workflow, and the default step cap.
    MESSAGE_REASONS = %w[halted step_limit].freeze
    OWNER = "owner"
    NO_SIGNATURES = [].freeze

    module_function

    def initial
      State.new(run: nil, workflow: nil, state: nil, step: nil, turns: 0, result: nil, blocked_reason: nil,
                sessions: {}, anomalies: [], turn: 0, turn_open: false, report: nil, completed: [],
                turn_role: nil, exits: DEFAULT_EXITS, principals: {}, script_step: nil, entered: Hash.new(0))
    end

    def fold(events, verified: NO_SIGNATURES)
      events.each_with_object(initial) { |e, s| apply!(s, e, verified) }
    end

    # Why an agent-authored step.reported would not be accepted in state s,
    # or nil when it would be. The write path dry-runs with this.
    def report_rejection(s, event)
      if event["author"] == OWNER
        return "no owner is bound to this run" unless s.principals.key?(OWNER)

        role = OWNER
      else
        m = AGENT_AUTHOR.match(event["author"].to_s)
        return "the event is not authored by an agent or the owner" unless m
        return "the event names run #{m[:run]}, not #{s.run}" unless m[:run] == s.run

        role = m[:role]
      end

      p = event["payload"] || {}
      step_name = p["step"]
      unless step_name == s.step
        return "step \"#{step_name}\" is not accepting a result right now (the run is in step \"#{s.step}\")"
      end
      return "the run is not live (it is #{s.state || "not started"})" unless s.running?
      return "step \"#{step_name}\" is not accepting a result right now (no turn is open)" unless s.turn_open
      # A human's turn is answered only by a signed owner event, never by an
      # agent whose role happens to share the name.
      if s.principals.key?(s.turn_role) && event["author"] != OWNER
        return "step \"#{step_name}\" is waiting for the #{s.turn_role}; only they can answer it"
      end
      unless role == s.turn_role
        return "role #{role} does not perform step \"#{step_name}\" (#{s.turn_role} does)"
      end
      return "exit \"#{p["exit"]}\" is not allowed in step \"#{step_name}\"" unless s.exits.include?(p["exit"])
      return "a result was already accepted for this turn" if s.report

      nil
    end

    def apply!(s, e, verified)
      author = e["author"]
      if author == RUNNER
        apply_runner!(s, e)
      elsif e["type"] == "step.reported" && (author == OWNER || AGENT_AUTHOR.match?(author.to_s))
        if author == OWNER && !verified.include?(e["seq"])
          s.anomalies << anomaly(e, "the event is not signed by the run's owner key; ignored")
        elsif (why = report_rejection(s, e))
          s.anomalies << anomaly(e, why)
        else
          p = e["payload"]
          s.report = { "seq" => e["seq"], "id" => e["id"], "step" => p["step"], "exit" => p["exit"],
                       "text_ref" => p["text_ref"], "turn" => s.turn }
          s.result = p["text_ref"]
        end
      elsif e["type"] == "run.dismissed" && author == OWNER
        dismiss!(s, e, verified)
      else
        s.anomalies << anomaly(e, "#{author} may not write #{e["type"]}; ignored")
      end
      s
    end

    # The owner has dealt with a blocked run: the inbox drops it, and the
    # state, reason and message stay as the run ended. Only the first
    # verified one after a blocked run.ended counts.
    def dismiss!(s, e, verified)
      why = dismissal_rejection(s, e, verified)
      return s.anomalies << anomaly(e, why) if why

      s.dismissed = { seq: e["seq"], note_ref: e.dig("payload", "note_ref") }
    end

    # Why a run.dismissed would not count, or nil when it would; the
    # `wf dismiss` refusals say the same things.
    def dismissal_rejection(s, e, verified)
      return "the event is not signed by the run's owner key; ignored" unless verified.include?(e["seq"])
      return "run.dismissed before the run ended blocked; ignored" unless s.state == :blocked
      return "run #{s.run} was already dismissed at ##{s.dismissed[:seq]}; ignored" if s.dismissed

      nil
    end

    def apply_runner!(s, e)
      p = e["payload"] || {}
      case e["type"]
      when "workflow.bound"
        s.run = e["run"]
        s.workflow = p["workflow"]
      when "run.started"
        s.state = :running
      when "step.entered"
        # The step being left is complete when it had an accepted report; the
        # runner transitions only on one, so this is the run's step history.
        if s.report && p["from"] == s.report["step"]
          s.completed << { "step" => s.report["step"], "exit" => s.report["exit"], "text_ref" => s.report["text_ref"],
                           "id" => s.report["id"] }
        end
        s.step = p["to"]
        # Bookkeeping for `entries`: how often this run entered each step.
        s.entered[p["to"]] += 1
        s.exits = p["exits"] || DEFAULT_EXITS
        # true or false is the marker; nil is a log from before it, where
        # the legacy script.started rule decides.
        s.script_step = p.key?("script") ? p["script"] == true : nil
        s.turn = 0
        s.turn_open = false
        s.turn_role = nil
        s.report = nil
      when "session.opened"
        s.sessions[p["role"]] = { tab_id: p["tab_id"], pane_id: p["pane_id"], status: nil }
      when "agent.signaled"
        (s.sessions[p["role"]] ||= { tab_id: nil, pane_id: nil, status: nil })[:status] = p["signal"]
      when "turn.started"
        s.turns += 1
        s.turn = p["turn"]
        s.turn_role = p["role"]
        s.turn_open = true
        s.report = nil
      when "turn.ended"
        s.turn_open = false
      when "run.ended"
        s.state = p["cause"].to_s.to_sym
        s.turn_open = false
        s.blocked_reason = p["reason"] if p["cause"] == "blocked"
        s.halt_message = p["message"] if p["cause"] == "blocked" && MESSAGE_REASONS.include?(p["reason"])
      when "worktree.created"
        s.worktree = { path: p["path"], branch: p["branch"], head: p["head"] }
      when "group.opened"
        s.group = p["group_id"]
      when "principal.bound"
        # Runner events are unsigned, so only the first binding per role
        # counts; a later one could swap in a forger's key.
        if s.principals.key?(p["role"])
          s.anomalies << anomaly(e, "role #{p["role"]} is already bound; a later principal.bound is ignored")
        else
          s.principals[p["role"]] = p["key_id"]
        end
      when "step.reported"
        # A script step's result: the runner ran it and observed the exit.
        # Only a step that step.entered marked script: true takes one; a script
        # step opens no turn, so any other runner report is ignored.
        if !s.script_step
          s.anomalies << anomaly(e, "runner step.reported in step #{p["step"]}, which is not a script step; ignored")
        elsif s.turn_open
          s.anomalies << anomaly(e, "runner step.reported while a #{s.turn_role} turn is open; ignored")
        elsif p["step"] == s.step && s.running? && !s.report
          s.report = { "seq" => e["seq"], "id" => e["id"], "step" => p["step"], "exit" => p["exit"],
                       "text_ref" => p["text_ref"], "turn" => s.turn }
          s.result = p["text_ref"]
        else
          s.anomalies << anomaly(e, "runner step.reported for step #{p["step"]} does not match the run")
        end
      when "script.started"
        # The legacy path for unmarked steps (see the module comment).
        s.script_step = true if s.script_step.nil? && p["step"] == s.step && s.turn_role.nil?
      when "script.pinned", "script.ended", "script.refused", "request.rejected"
        nil
      else
        s.anomalies << anomaly(e, "unknown event type #{e["type"]}")
      end
    end

    def anomaly(e, why) = { seq: e["seq"], type: e["type"], author: e["author"], reason: why }
  end
end
