# frozen_string_literal: true

module Wf
  # Turn prompts are generated from the step declaration so the protocol text
  # never drifts from the workflow.
  module Render
    module_function

    # Earlier results longer than this are cut in the prompt; the full text
    # stays in its blob, whose path the prompt gives.
    EARLIER_TEXT_LIMIT = 2000

    # earlier: [{step:, exit:, text:, path:}] for each completed step, oldest
    # first. base: the commit the run's worktree started from, if any.
    # owner: the run binds an owner, so the agent may `wf ask`.
    # fresh: earlier is the whole run, for a session shown nothing yet; when
    # false it is only what is new since the session's last turn.
    def turn(request:, step:, earlier: [], base: nil, owner: false, fresh: true)
      <<~PROMPT
        ## Request
        #{request}
        #{earlier_section(earlier, base, fresh: fresh)}
        ## Your task (step: #{step.name})
        #{step.prompt}

        ## How to finish
        #{finish_lines(step, owner: owner)}
        Run exactly one of these, then stop.#{"\n#{ASK_LINE}" if owner}
      PROMPT
    end

    ASK_LINE = 'To ask the owner something without ending this step, run:  wf ask "<question>"  ' \
               "(it also works for a question you can keep working around). " \
               "If something only the owner can fix stops you (a locked signing key, a login, a permission prompt, " \
               "a missing secret), run wf ask with what you need and stop; the owner's reply arrives as your next " \
               "message, then carry on."

    # What the runner types into the agent's tab once the owner has replied
    # to its question (cycle ask-the-owner 01).
    def answer(question:, answer:, step:)
      <<~TEXT
        ## The owner's answer
        You asked: #{question.strip}

        #{answer.strip}

        Continue step "#{step.name}".
        #{finish_lines(step, owner: true)}
        Run exactly one of these, then stop.
        #{ASK_LINE}
      TEXT
    end

    NOT_REPEATED = "Results you were shown before are not repeated; wf show $WF_RUN lists them all."

    def earlier_section(earlier, base, fresh: true)
      return "" if earlier.empty?

      lines = if fresh
                ["", "## Earlier steps",
                 *("The run started from commit #{base} ($WF_BASE); `git diff $WF_BASE` shows the run's changes so far." if base)]
              else
                ["", "## Earlier steps (new since your last turn)", NOT_REPEATED]
              end
      earlier.each do |e|
        text = e[:text].to_s.strip
        if text.length > EARLIER_TEXT_LIMIT
          text = "#{text[0, EARLIER_TEXT_LIMIT]}\n[wf: cut at #{EARLIER_TEXT_LIMIT} characters; full text in #{e[:path]}]"
        end
        lines << "" << "### #{e[:step]} (#{e[:exit]})" << (text.empty? ? "(no text)" : text)
      end
      "#{lines.join("\n")}\n"
    end

    def reminder(step)
      "You have not reported a result for step \"#{step.name}\". Run #{step.exits.map { |x| command(x) }.join(" or ")}."
    end

    # owner: with an owner to ask, wf blocked is only for a step that cannot
    # be done at all; the rest goes to wf ask.
    def finish_lines(step, owner: false)
      step.exits.map do |x|
        case x
        when DONE then "When you are done, run:  #{command(x, "<one-paragraph summary>")}"
        when BLOCKED
          if owner then "If the step cannot be done at all, even with the owner's help, run:  #{command(x)}"
          else "If you cannot proceed, run:  #{command(x)}"
          end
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
