# frozen_string_literal: true

module Wf
  # Turn prompts are generated from the step declaration so the protocol text
  # never drifts from the workflow.
  module Render
    module_function

    # An earlier result longer than this is not pasted whole: the prompt
    # shows its opening (the first EARLIER_HEAD_LINES lines, at most
    # EARLIER_HEAD_CHARS characters), its size, and the blob's path, and
    # tells the agent to read the file (cycle prompt-shaping 02, decision B1).
    EARLIER_TEXT_LIMIT = 2000
    EARLIER_HEAD_LINES = 20
    EARLIER_HEAD_CHARS = 1000
    # The line after an opening.
    EARLIER_CUT = /^\[wf: \d+ characters in all; read the whole result: /

    # earlier: [{step:, exit:, text:, path:}] for each completed step, oldest
    # first. base: the commit the run's worktree started from, if any.
    # owner: the run binds an owner, so the agent may `wf ask`.
    # fresh: earlier is the whole run, for a session shown nothing yet; when
    # false it is only what is new since the session's last turn; :chosen,
    # the results the step's shows: names.
    # wf: how the agent runs wf (Runner#agent_wf: an adopted agent's spells
    # the run's environment). run: the run's id for an agent whose shell may
    # lack that environment (an adopted tab, which herdr may have restored):
    # the base commit and the run are spelled, not $WF_BASE and $WF_RUN.
    def turn(request:, step:, earlier: [], base: nil, owner: false, fresh: true, wf: "wf", run: nil)
      <<~PROMPT
        ## Request
        #{request}
        #{earlier_section(earlier, base, fresh: fresh, wf: wf, run: run)}
        ## Your task (step: #{step.name})
        #{step.prompt}

        ## How to finish
        #{finish_lines(step, owner: owner, wf: wf)}
        Run exactly one of these, then stop.#{"\n#{ask_line(wf)}" if owner}
      PROMPT
    end

    ASK_LINE = 'To ask the owner something without ending this step, run:  wf ask "<question>"  ' \
               "(it also works for a question you can keep working around). " \
               'Offer choices with --option "<label>: <why>" (2 to 4; your recommendation first, and say so); ' \
               "the owner can always answer outside them. " \
               "If something only the owner can fix stops you (a locked signing key, a login, a permission prompt, " \
               "a missing secret), run wf ask with what you need and stop; the owner's reply arrives as your next " \
               "message, then carry on."

    def ask_line(wf = "wf") = wf == "wf" ? ASK_LINE : ASK_LINE.sub("wf ask \"") { "#{wf} ask \"" }

    # What the runner types into the agent's tab once the owner has replied
    # to its question (cycle ask-the-owner 01). With a pick (cycle
    # structured-questions 02) the answer names the option the owner picked,
    # from the question's options, and the answer text is their note. A plain
    # answer to a question with options (03) is "none of your options".
    def answer(question:, answer:, step:, wf: "wf", options: [], pick: nil)
      reply = if pick then picked(options, pick, answer)
              elsif options.any? then other(answer, wf)
              else answer.strip
              end
      <<~TEXT
        ## The owner's answer
        You asked: #{question.strip}

        #{reply}

        Continue step "#{step.name}".
        #{finish_lines(step, owner: true, wf: wf)}
        Run exactly one of these, then stop.
        #{ask_line(wf)}
      TEXT
    end

    def picked(options, pick, note)
      n = options.index { |o| o[:label] == pick }
      description = options[n][:description] if n
      lines = ["picked: #{pick}", "The owner picked option #{n + 1}: #{pick}#{" (#{description})" if description}."]
      lines << "Their note: #{note.strip}" unless note.strip.empty?
      lines.join("\n")
    end

    def other(answer, wf)
      "picked: other\nThe owner chose none of your options. Their answer: #{answer.strip}\n" \
        "Reconsider how you framed the question before you carry on; if you still need a decision, ask again with #{wf} ask."
    end

    # An owner step with shows: (cycle prompt-shaping 03): its question, then
    # the chosen results. Without shows: the prompt is the question alone.
    def owner(step:, earlier:, base: nil)
      "#{step.prompt}\n#{earlier_section(earlier, base, fresh: :chosen)}"
    end

    # What that prompt says before its results.
    def owner_opening(step:, base: nil)
      "#{step.prompt}\n#{earlier_head(base, fresh: :chosen).join("\n")}\n"
    end

    NOT_REPEATED = "Results you were shown before are not repeated; wf show $WF_RUN lists them all."

    def earlier_section(earlier, base, fresh: true, wf: "wf", run: nil)
      return "" if earlier.empty?

      lines = earlier_head(base, fresh: fresh, wf: wf, run: run)
      earlier.each do |e|
        text = e[:text].to_s.strip
        lines << ""
        if text.length > EARLIER_TEXT_LIMIT
          lines << "### #{e[:step]} (#{e[:exit]}, #{text.length} characters; read the file)" << opening(text) <<
            "[wf: #{text.length} characters in all; read the whole result: #{e[:path]}]"
        else
          lines << "### #{e[:step]} (#{e[:exit]})" << (text.empty? ? "(no text)" : text)
        end
      end
      "#{lines.join("\n")}\n"
    end

    # The section's heading when it has the results a step's shows: names.
    CHOSEN = "## Earlier steps (chosen for this step)"

    # The section's lines before its results.
    def earlier_head(base, fresh: true, wf: "wf", run: nil)
      base_line = if run
                    "The run started from commit #{base}; `git diff #{base}` shows the run's changes so far."
                  else
                    "The run started from commit #{base} ($WF_BASE); `git diff $WF_BASE` shows the run's changes so far."
                  end
      not_repeated = run ? NOT_REPEATED.sub("wf show $WF_RUN") { "#{wf} show #{run}" } : NOT_REPEATED
      if fresh == :chosen
        ["", CHOSEN, *(base_line if base)]
      elsif fresh
        ["", "## Earlier steps", *(base_line if base)]
      else
        ["", "## Earlier steps (new since your last turn)", not_repeated]
      end
    end

    def opening(text)
      text.lines.first(EARLIER_HEAD_LINES).join.chomp[0, EARLIER_HEAD_CHARS].rstrip
    end

    def reminder(step, wf: "wf")
      "You have not reported a result for step \"#{step.name}\". Run #{step.exits.map { |x| command(x, wf: wf) }.join(" or ")}."
    end

    # owner: with an owner to ask, wf blocked is only for a step that cannot
    # be done at all; the rest goes to wf ask.
    def finish_lines(step, owner: false, wf: "wf")
      step.exits.map do |x|
        case x
        when DONE then "When you are done, run:  #{command(x, "<one-paragraph summary>", wf: wf)}"
        when BLOCKED
          if owner then "If the step cannot be done at all, even with the owner's help, run:  #{command(x, wf: wf)}"
          else "If you cannot proceed, run:  #{command(x, wf: wf)}"
          end
        else "To finish with #{x}, run:  #{command(x, wf: wf)}"
        end
      end.join("\n")
    end

    def command(exit_name, placeholder = nil, wf: "wf")
      case exit_name
      when DONE then "#{wf} done \"#{placeholder || "<summary>"}\""
      when BLOCKED then "#{wf} blocked \"#{placeholder || "<why>"}\""
      else "#{wf} post step.reported exit=#{exit_name} \"#{placeholder || "<text>"}\""
      end
    end
  end
end
