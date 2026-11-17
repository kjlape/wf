# frozen_string_literal: true

module Wf
  module Executors
    # Executes a step performed by an agent: launch (or reuse) the role's
    # session, wait for ready, then run turns until the agent posts an
    # accepted step.reported or retries run out.
    class Agent
      # How long a continuous `unknown` status (with the process alive) counts
      # as "ready" at startup, for harnesses herdr does not recognize.
      UNKNOWN_READY_GRACE = 10

      def initialize(runner)
        @r = runner
      end

      def call(step)
        agent = @r.definition.agent(step.by)
        session = @r.session_for(agent, step)
        @r.warn_without_status(step)

        case wait_ready(session)
        when :no_ready then return ended("no_ready")
        when :exited then return ended("harness_exited")
        end

        turn = 1
        loop do
          prompt = if turn == 1
                     Render.turn(request: @r.request, step: step, earlier: @r.earlier_steps, base: @r.workspace.base)
                   else
                     Render.reminder(step)
                   end
          @r.append("turn.started", role: session.role, turn: turn, round: 0, prompt_ref: @r.blob(prompt))
          @r.adapter.send_text(session.handle, prompt)

          outcome, report = watch_turn(session, step, turn)
          case outcome
          when :reported
            @r.append("turn.ended", role: session.role, turn: turn, outcome: "reported")
            return Runner::Reported.new(exit: report["exit"], cause_ref: report["id"], turn: turn,
                                        text_ref: report["text_ref"])
          when :exited
            @r.append("turn.ended", role: session.role, turn: turn, outcome: "error", message: "harness exited")
            return ended("harness_exited")
          when :no_result
            @r.append("turn.ended", role: session.role, turn: turn, outcome: "no_result")
            return ended("no_result") if turn > @r.limits[:no_result_retries]

            @r.say "#{session.role} posted no result for step #{step.name}; reminding (turn #{turn + 1})"
            turn += 1
          end
        end
      end

      private

      def ended(reason) = Runner::Ended.new(cause: "blocked", reason: reason, rc: 1)

      def wait_ready(session)
        return :ready unless @r.status_capable?

        deadline = @r.clock.now + @r.limits[:start_timeout]
        unknown_since = nil
        loop do
          status, = @r.observe(session)
          return :ready if status == :idle
          unless @r.adapter.alive?(session.handle)
            @r.signal_exit(session)
            return :exited
          end

          if status == :unknown
            unknown_since ||= @r.clock.now
            return :ready if @r.clock.now - unknown_since >= [UNKNOWN_READY_GRACE, @r.limits[:start_timeout]].min
          else
            unknown_since = nil
          end
          return :no_ready if @r.clock.now >= deadline

          @r.clock.sleep(@r.poll_interval)
        end
      end

      def watch_turn(session, step, turn)
        started_at = @r.clock.now
        timeout = @r.turn_timeout_for(step)
        loop do
          @r.clock.sleep(@r.poll_interval)
          status, edge = @r.observe(session)

          if (report = accepted_report(step, turn))
            settle(session) unless %i[idle unknown].include?(status)
            return [:reported, report]
          end
          unless @r.adapter.alive?(session.handle)
            @r.signal_exit(session)
            return [:exited, nil]
          end
          if edge == :idle
            # The post may land just after the idle edge: read the log once more.
            report = accepted_report(step, turn)
            return report ? [:reported, report] : [:no_result, nil]
          end
          return [:no_result, nil] if status == :unknown && @r.clock.now - started_at >= timeout
        end
      end

      # After a result, wait for the agent to go idle so the next prompt is not
      # typed into a busy session. Bounded by settle_timeout.
      def settle(session)
        deadline = @r.clock.now + @r.limits[:settle_timeout]
        loop do
          @r.clock.sleep(@r.poll_interval)
          status, = @r.observe(session)
          return if %i[idle unknown].include?(status) || @r.clock.now >= deadline
          return @r.signal_exit(session) unless @r.adapter.alive?(session.handle)
        end
      end

      def accepted_report(step, turn)
        report = @r.projection.report
        report if report && report["step"] == step.name && report["turn"] == turn
      end
    end
  end
end
