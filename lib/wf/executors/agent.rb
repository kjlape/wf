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

      # How long an agent may stay idle after a prompt is typed before a
      # detach no longer waits for it to start (herdr gives it 5 s).
      PROMPT_GRACE = 10

      def initialize(runner)
        @r = runner
      end

      # resume: the agent turn that was in progress when a runner died
      # (Replay#open_turn), or nil. An adopted tab is watched at that turn
      # without the prompt typed in again; a new tab gets a full prompt, in
      # the turn after the one it replaces, which does not count toward
      # no_result_retries.
      def call(step, resume: nil)
        agent = @r.definition.agent(step.by)
        session = @r.session_for(agent, step)
        @r.warn_without_status(step)

        turn = first = 1
        watching = false
        if resume && session.adopted
          turn = resume[:turn]
          first = resume[:first]
          watching = resume[:open]
          if !watching
            return ended("no_result") if turn - first + 1 > @r.limits[:no_result_retries]

            turn += 1
          end
        elsif resume
          if resume[:open]
            @r.append("turn.ended", role: session.role, turn: resume[:turn], outcome: "error", message: Replay::LOST)
          end
          turn = first = resume[:turn] + 1
        end

        unless session.adopted
          case wait_ready(session)
          when :no_ready then return ended("no_ready")
          when :exited then return ended("harness_exited")
          when :unseen then return unseen(agent, step) unless @r.turn_timeout_chosen?(step)
          end
        end

        loop do
          unless watching
            prompt = turn == first ? render_turn(step, session) : Render.reminder(step, wf: @r.agent_wf(session))
            @r.append("turn.started", role: session.role, turn: turn, round: 0, prompt_ref: @r.blob(prompt))
            @r.adapter.send_text(session.handle, prompt)
          end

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
            return ended("no_result") if turn - first + 1 > @r.limits[:no_result_retries]

            if watching
              @r.say "#{session.role} finished while no runner listened; reminding (turn #{turn + 1})"
            else
              @r.say "#{session.role} posted no result for step #{step.name}; reminding (turn #{turn + 1})"
            end
            turn += 1
          end
          watching = false
        end
      end

      private

      # shows: picks the earlier results; without it, what this session has
      # not been shown (cycle prompt-shaping 01, 03).
      def render_turn(step, session)
        state = @r.projection
        earlier, fresh = if step.shows
                           [@r.shown_steps(step.shows, state: state), :chosen]
                         else
                           [@r.earlier_steps(role: session.role, state: state), state.fresh_for?(session.role)]
                         end
        Render.turn(request: @r.request, step: step, earlier: earlier, base: @r.workspace.base,
                    owner: @r.definition.human?, fresh: fresh, wf: @r.agent_wf(session),
                    run: (@r.run if session.adopted))
      end

      def ended(reason) = Runner::Ended.new(cause: "blocked", reason: reason, rc: 1)

      # A status-capable mux that never saw the agent cannot say when its turn
      # ends, so the turn would last until turn_timeout: say so now instead
      # (cycle decoupling-core 07). A workflow that chose a turn_timeout runs
      # such an agent anyway.
      def unseen(agent, step)
        opened = @r.store.events(@r.run).reverse_each
                   .find { |e| e["type"] == "session.opened" && e.dig("payload", "role") == agent.name }
        command = opened&.dig("payload", "command").to_s
        command = "#{command[0, 120]}…" if command.length > 120
        hint = @r.adapter.unseen_hint&.then { " (#{_1})" }
        Runner::Ended.new(cause: "blocked", reason: "agent_unseen", rc: 1,
                          message: "agent :#{agent.name} (#{command}): the mux never saw it as an agent, so wf cannot " \
                                   "tell when its turn ends#{hint}. To run it anyway, with turns ended only by a " \
                                   "result or a timeout, set limits turn_timeout: or step :#{step.name}, turn_timeout:")
      end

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
            return :unseen if @r.clock.now - unknown_since >= [UNKNOWN_READY_GRACE, @r.limits[:start_timeout]].min
          else
            unknown_since = nil
          end
          return :no_ready if @r.clock.now >= deadline

          @r.clock.sleep(@r.poll_interval)
        end
      end

      # While the agent's question (cycle ask-the-owner 01) is open and not yet
      # delivered, an idle agent is waiting, not done, and the turn timeout
      # does not run; it starts again from the delivery. A stop request pauses
      # the run in place while the question is unanswered and the agent idle
      # (or its status unknown): an agent may keep working around a `wf ask`,
      # and pausing under it would refuse its `wf done`. An answer not yet
      # delivered is delivered first (cycle daemon 06).
      #
      # A detach request (cycle detach 03) lets the run go at any poll the
      # turn did not end at, busy or idle: the agent keeps working in its tab
      # and a question stays open, or its answer undelivered, all for the
      # daemon's runner to adopt. Only here: a prompt recorded before this loop is always
      # typed in first. Not while the agent has yet to start on it, for up to
      # PROMPT_GRACE: the daemon's runner would take the idle agent for one
      # that finished, and remind it.
      def watch_turn(session, step, turn)
        started_at = @r.clock.now
        timeout = @r.turn_timeout_for(step)
        loop do
          @r.clock.sleep(@r.poll_interval)
          status, edge = @r.observe(session)
          state = @r.projection

          if (report = accepted_report(step, turn, state))
            settle(session) unless %i[idle unknown].include?(status)
            return [:reported, report]
          end
          unless @r.adapter.alive?(session.handle)
            @r.signal_exit(session)
            return [:exited, nil]
          end
          if (question = waiting_question(state, step, session))
            if question[:answer_ref] && %i[idle unknown].include?(status)
              deliver(session, step, question)
              started_at = @r.clock.now
            elsif question[:answer_ref] # the daemon's runner delivers it then
              @r.detach_if_asked!(waiting: "agent")
            elsif edge == :idle && (report = accepted_report(step, turn))
              return [:reported, report]
            else
              @r.pause_if_stopping!(waiting: "question") if %i[idle unknown].include?(status)
              @r.detach_if_asked!(waiting: "question")
            end
            next
          end
          if edge == :idle
            # The post may land just after the idle edge: read the log once more.
            report = accepted_report(step, turn)
            return report ? [:reported, report] : [:no_result, nil]
          end
          return [:no_result, nil] if status == :unknown && @r.clock.now - started_at >= timeout

          # Idle here with no edge is idle since before the prompt.
          starting = session.signal == :idle && @r.clock.now - started_at < PROMPT_GRACE
          @r.detach_if_asked!(waiting: "agent") unless starting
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

      # The run's open, undelivered question from this step's agent, if any.
      # Says so once per question.
      def waiting_question(state, step, session)
        q = state.question
        return unless q && !q[:delivered] && q[:step] == step.name && q[:role] == session.role

        unless @announced == q[:id]
          @announced = q[:id]
          @r.say "#{session.role} asks: #{@r.store.blob(q[:text_ref]).lines.first.to_s.strip}"
        end
        q
      end

      def deliver(session, step, question)
        text = Render.answer(question: @r.store.blob(question[:text_ref]), answer: @r.store.blob(question[:answer_ref]),
                             step: step, wf: @r.agent_wf(session), options: question[:options], pick: question[:pick])
        @r.adapter.send_text(session.handle, text)
        # Recorded like a turn's prompt, so the log shows what was typed in.
        @r.append("question.delivered", question: question[:id], prompt_ref: @r.blob(text))
        @r.say "answer delivered to #{session.role}"
      end

      def accepted_report(step, turn, state = @r.projection)
        report = state.report
        report if report && report["step"] == step.name && report["turn"] == turn
      end
    end
  end
end
