# frozen_string_literal: true

module Wf
  # Turn prompts are generated from the step declaration so the protocol text
  # never drifts from the workflow.
  module Render
    module_function

    def turn(request:, step:)
      <<~PROMPT
        ## Request
        #{request}

        ## Your task (step: #{step.name})
        #{step.prompt}

        ## How to finish
        #{finish_lines(step)}
        Run exactly one of these, then stop.
      PROMPT
    end

    def reminder(step)
      "You have not reported a result for step \"#{step.name}\". Run #{step.exits.map { |x| command(x) }.join(" or ")}."
    end

    def finish_lines(step)
      step.exits.map do |x|
        case x
        when DONE then "When you are done, run:  #{command(x, "<one-paragraph summary>")}"
        when BLOCKED then "If you cannot proceed, run:  #{command(x)}"
        else "To finish with #{x}, run:  #{command(x)}"
        end
      end.join("\n")
    end

    def command(exit_name, placeholder = nil)
      case exit_name
      when DONE then "wf done \"#{placeholder || "<summary>"}\""
      when BLOCKED then "wf blocked \"#{placeholder || "<why>"}\""
      else "wf post step.reported exit=#{exit_name} \"#{placeholder || "<text>"}\""
      end
    end
  end
end
