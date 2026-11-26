# frozen_string_literal: true

require "json"
require_relative "script"
require_relative "agent"

module Wf
  module Executors
    # Executes a step performed by a script declared with fallback: (cycle
    # hardening-and-promotion 02, rung R3 of the hardening ladder). The
    # script runs first, with a script step's input. When it decides (exit 0
    # and a JSON verdict on stdout, {"exit": "<one of the step's exits>",
    # "text": "..."}), the runner reports that exit, and the run goes on as
    # if the agent had said it. Anything else hands the same step to the
    # fallback agent, with the step's prompt and why the script did not
    # decide: exit 2 (escalate, its stdout the note), or an answer that is
    # not a verdict, or any other exit. So a broken script only ever sends
    # more work to the agent, never less. The hand-off is recorded as
    # step.escalated.
    class Fallback
      def initialize(runner)
        @r = runner
      end

      # How a script's run (a Script::Ran) answers a step that offers exits:
      # [verdict, nil] when it decided ({"exit" => ..., "text" => ...}), or
      # [nil, the note] when it did not. wf agree judges a candidate the same
      # way.
      def self.verdict(exits, ran)
        res = ran.result
        return [nil, ran.text] if !res.timed_out && res.rc == 2
        unless res.rc&.zero? && !res.timed_out
          return [nil, "wf: #{ran.command} #{failure(res)}, so it did not decide.\n#{ran.text}"]
        end

        data = begin
          JSON.parse(ran.text)
        rescue JSON::ParserError
          nil
        end
        unless data.is_a?(Hash) && data["exit"].is_a?(String) && (data["text"].nil? || data["text"].is_a?(String))
          return [nil, "wf: #{ran.command}'s answer is not a JSON verdict ({\"exit\": ..., \"text\": ...}), " \
                       "so it did not decide:\n#{ran.text}"]
        end

        decidable = exits - [BLOCKED]
        unless decidable.include?(data["exit"])
          return [nil, "wf: #{ran.command} answered #{data["exit"].inspect}, which is not one of this step's exits " \
                       "(#{decidable.join(", ")}), so it did not decide:\n#{ran.text}"]
        end

        [data, nil]
      end

      def self.failure(res)
        return "timed out" if res.timed_out
        return "was killed by signal #{res.signal}" if res.rc.nil?

        "exited #{res.rc}"
      end

      # resume: the agent turn that was open when a runner died. The script
      # had already escalated (only the agent opens turns), so the agent goes
      # on with the note the log recorded.
      def call(step, resume: nil)
        return to_agent(step, recorded_note(step), resume: resume) if resume

        script = Script.new(@r)
        ran = script.execute(step)
        note = if ran.is_a?(Runner::Reported)
                 @r.store.blob(ran.text_ref) # a pinned file changed; nothing ran
               else
                 verdict, why = Fallback.verdict(step.handled, ran)
                 return script.report(step, verdict["exit"], verdict["text"].to_s) if verdict

                 why
               end
        @r.append("step.escalated", step: step.name, to: fallback(step), note_ref: @r.blob(note))
        @r.say "step #{step.name}: #{step.by} escalated it to #{fallback(step)}"
        to_agent(step, note)
      end

      private

      def fallback(step) = @r.definition.script(step.by).fallback

      def recorded_note(step)
        esc = @r.store.events(@r.run).reverse_each.find do |e|
          e["type"] == "step.escalated" && e.dig("payload", "step") == step.name
        end
        esc ? @r.store.blob(esc.dig("payload", "note_ref")) : ""
      end

      # The same step, by the fallback agent, told why the script handed it on.
      def to_agent(step, note, resume: nil)
        run = @r.definition.script(step.by).run
        prompt = "#{step.prompt}\n\n#{run.is_a?(String) ? run : step.by} looked first and handed this step to you:\n" \
                 "#{note.strip}"
        agent_step = Step.new(**step.to_h, kind: :agent, by: fallback(step), prompt: prompt).freeze
        Agent.new(@r).call(agent_step, resume: resume)
      end
    end
  end
end
