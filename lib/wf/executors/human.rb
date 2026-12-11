# frozen_string_literal: true

module Wf
  module Executors
    # Executes a step performed by a human: no tab. The runner opens a turn
    # whose prompt is the question, then waits for an accepted, signed owner
    # step.reported. There is no timeout: the owner decides. A stop request
    # pauses the run in place, the turn left open (cycle daemon 06).
    class Human
      TURN = 1

      def initialize(runner)
        @r = runner
      end

      # resume: the owner's turn a dead runner left open (Replay#open_turn).
      # It goes on waiting for it: no second turn.started, so the inbox entry
      # and its prompt stay as they were.
      def call(step, resume: nil)
        role = step.by
        unless resume && resume[:open]
          prompt = step.shows ? Render.owner(step: step, earlier: @r.shown_steps(step.shows), base: @r.workspace.base) : step.prompt
          @r.append("turn.started", role: role, turn: TURN, round: 0, prompt_ref: @r.blob(prompt), **shown(step))
        end
        @r.say "#{role}, step #{step.name} asks: #{step.prompt}"
        @r.say "waiting for #{role}: wf answer #{step.exits.join("|")} \"<text>\""
        loop do
          @r.clock.sleep(@r.poll_interval)
          report = @r.projection.report
          unless report && report["step"] == step.name && report["turn"] == TURN
            @r.pause_if_stopping!(waiting: "owner")
            @r.detach_if_asked!(waiting: "owner")
            next
          end

          @r.append("turn.ended", role: role, turn: TURN, outcome: "reported")
          return Runner::Reported.new(exit: report["exit"], cause_ref: report["id"], turn: TURN,
                                      text_ref: report["text_ref"])
        end
      end

      private

      # The prompt cuts a long result; what goes out through a hook shows it
      # whole (Hooks::Kinds::Step), from these: the ids of the reports shown,
      # and what the prompt says before them.
      def shown(step)
        return {} unless step.shows&.any?

        { opening_ref: @r.blob(Render.owner_opening(step: step, base: @r.workspace.base)), shows: step.shows }
      end
    end
  end
end
