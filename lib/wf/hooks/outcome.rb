# frozen_string_literal: true

require_relative "../projection"
require_relative "../signatures"
require_relative "../views/inbox"

module Wf
  module Hooks
    # How a question ended, from its run's log (slice 05). Pure. Every string
    # wf posts when it closes a remote item is here, and the note for a held
    # answer it drops then.
    module Outcome
      # The closing comment.
      ANSWERED_VIA = "Answered via %<hook>s (%<author>s): %<answer>s"
      ANSWERED_VIA_OTHER = "Answered via %<hook>s: %<answer>s" # another hook than the item's
      ANSWERED_HERE = "Answered in wf: %<answer>s"
      PICKED = "picked %<label>s."
      STEP_ENDED = "Closed: step %<step>s ended before an answer."
      RUN_ENDED = "Closed: the run ended (%<state>s) before an answer."

      # The note (the state's `ignored`) for a held answer that is dropped.
      DROPPED = "held answer dropped: %<why>s"
      WHY_VIA = "the question was answered via %<hook>s"
      WHY_HERE = "the question was answered in wf"
      WHY_STEP_ENDED = "the step ended"
      WHY_RUN_ENDED = "the run ended"

      # An answer's first line, cut at this many characters (a service caps
      # a comment's length).
      ANSWER_MAX = 200

      # kind and text go to the adapter (PROTOCOL.md, close); dropped is the
      # note for a held answer; via is the answer's, {hook:, author:, url:},
      # or nil.
      Ended = Data.define(:kind, :text, :dropped, :via)

      module_function

      # The question's end, or nil while it is open and unanswered, its run
      # live, stale or paused (O4). hook: the name of the hook whose item it
      # is. blob: a blob's text by its ref.
      def for(events, question_id, hook:, blob:)
        question, ended_by = last_seen(events, question_id)
        return unless question
        return answered(question, hook, blob) if question[:answer_seq]

        case ended_by&.fetch("type")
        when "step.entered"
          ended("step_ended", format(STEP_ENDED, step: question[:step]), WHY_STEP_ENDED)
        when "run.ended"
          ended("run_ended", format(RUN_ENDED, state: ended_by.dig("payload", "cause")), WHY_RUN_ENDED)
        end
      end

      # The question as it last stood, and the event that ended it, if one
      # did. The projection keeps only a run's open question and the last one
      # closed, so this watches it fold.
      def last_seen(events, id)
        verified = Signatures.verified(events)
        state = Projection.initial
        question = nil
        events.each do |e|
          Projection.apply!(state, e, verified)
          if state.question&.fetch(:id) == id
            question = state.question
          elsif question
            return [question, e]
          end
        end
        [question, nil]
      end

      def answered(question, hook, blob)
        answer = answer(question, blob)
        via = question[:via]
        return ended("answered_local", format(ANSWERED_HERE, answer: answer), WHY_HERE) unless via

        text = format(via[:hook] == hook ? ANSWERED_VIA : ANSWERED_VIA_OTHER, hook: via[:hook], author: via[:author], answer: answer)
        ended("answered_remote", text, format(WHY_VIA, hook: via[:hook]), via)
      end

      def answer(question, blob)
        return format(PICKED, label: question[:pick]) if question[:pick]

        line = Views::Inbox.first_line(blob.call(question[:answer_ref]))
        line.length > ANSWER_MAX ? "#{line[0, ANSWER_MAX - 1]}…" : line
      end

      def ended(kind, text, why, via = nil)
        Ended.new(kind: kind, text: text, dropped: format(DROPPED, why: why), via: via)
      end
    end
  end
end
