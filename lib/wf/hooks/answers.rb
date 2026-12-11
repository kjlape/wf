# frozen_string_literal: true

require "time"

module Wf
  module Hooks
    # The answer rules (pitch decisions 10 and 11, owner answer O2), applied
    # in the core for every adapter (P1). Pure: one item's signals in, its
    # answer and what was ignored out.
    module Answers
      NOT_WHITELISTED = "not on the whitelist"
      OTHERS_COMMENT = "a 👍 on another person's comment answers nothing"
      TAKEN = "an answer was already taken"

      module_function

      # signals: every comment and 👍 the item has now (PROTOCOL.md, poll).
      # whitelist: the remote identities whose signals count, compared
      # ignoring case (Hooks.fold). options: how many options the question offers.
      #
      # The 👍 is the send button. Candidates, each completed at a time: a
      # whitelisted 👍 on option N picks it, with the same person's own
      # comments made before it as the note; a whitelisted 👍 on the person's
      # own comment answers in its words, outside the options; on a question
      # without options a whitelisted comment answers by itself. The earliest
      # wins, the lower id when two are at one time. A comment without text (an
      # image, say) answers nothing.
      #
      # held: {author, since} when an answer is held (Poll): its author's
      # candidates come before anyone else's, the newest 👍 of those after
      # since, else their earliest: a later comment alone changes nothing. since is the time of the author's last candidate
      # when the hold started, so what was in place then changes nothing.
      #
      # Returns {answer: {text, pick, author, at, id} or nil, ignored: [{id,
      # author, why}], since: what a hold of the answer has}, ignored in time
      # order; id names the signal (comment:<id> or
      # thumbs_up:<comment_id>:<by>) so each is noted once. A holder's own
      # other candidates are not ignored, only not chosen.
      def decide(signals, whitelist:, options:, held: nil)
        allowed = whitelist.to_set { |w| Hooks.fold(w) }
        comments = signals.select { |s| s["kind"] == "comment" }
        by_id = comments.to_h { |c| [c["id"], c] }
        ignored = []
        candidates = []
        timed(signals).each do |s|
          who = s["kind"] == "comment" ? s["author"] : s["by"]
          if s["kind"] == "comment"
            next if s["option"] # wf's own option comment: not a person's signal

            next ignored << note(s, who, NOT_WHITELISTED) unless allowed.include?(Hooks.fold(who))

            candidates << answer(s, s["text"], nil, s["id"]) if options.zero? && !blank?(s)
          elsif s["kind"] == "thumbs_up"
            on = by_id[s["comment_id"]] or next
            next ignored << note(s, who, NOT_WHITELISTED) unless allowed.include?(Hooks.fold(who))

            if on["option"]
              next unless on["option"].between?(1, options)

              candidates << answer(s, note_text(comments, who, s["at"]), on["option"], id(s))
            elsif Hooks.same_name?(on["author"], who)
              candidates << answer(s, on["text"], nil, on["id"]) unless blank?(on)
            else
              ignored << note(s, who, OTHERS_COMMENT)
            end
          end
        end
        # A later 👍 on the very comment that answered is not another answer.
        chosen, since, holds = choose(candidates.sort_by { |c| [Time.iso8601(c[:at]), c[:id]] }, held)
        candidates.each do |c|
          next if c[:on] == chosen[:on] || (holds && Hooks.same_name?(c[:author], chosen[:author]))

          ignored << { id: c[:id], author: c[:author], why: TAKEN, at: c[:at] }
        end
        { answer: chosen&.except(:on), ignored: timed(ignored).map { |i| i.except(:at) }, since: since }
      end

      # [the answer, its hold's since, whether its author held it already] of
      # the candidates, in time order.
      def choose(candidates, held)
        by = ->(author) { candidates.select { |c| Hooks.same_name?(c[:author], author) } }
        mine = held ? by.(held[:author]) : []
        unless mine.empty?
          newer = mine.reverse.find { |c| c[:id].start_with?("thumbs_up:") && Time.iso8601(c[:at]) > Time.iso8601(held[:since]) }
          return [newer || mine.first, held[:since], true]
        end

        first = candidates.first
        [first, first && by.(first[:author]).last[:at], false]
      end

      # Sorted by time, ties kept in the order given.
      def timed(list) = list.each_with_index.sort_by { |x, i| [Time.iso8601(x["at"] || x[:at]), i] }.map(&:first)

      def blank?(comment) = comment["text"].strip.empty?

      def id(signal)
        signal["kind"] == "comment" ? "comment:#{signal["id"]}" : "thumbs_up:#{signal["comment_id"]}:#{Hooks.fold(signal["by"])}"
      end

      def note(signal, who, why) = { id: id(signal), author: who, why: why, at: signal["at"] }

      def answer(signal, text, pick, on)
        { text: text.to_s.strip, pick: pick, author: signal["author"] || signal["by"], at: signal["at"], id: id(signal), on: on }
      end

      # The same person's own comments, not options, made before the 👍.
      def note_text(comments, who, at)
        mine = comments.select { |c| !c["option"] && Hooks.same_name?(c["author"], who) && Time.iso8601(c["at"]) < Time.iso8601(at) }
        timed(mine).map { |c| c["text"].strip }.join("\n\n")
      end
    end
  end
end
