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
      # ignoring case. options: how many options the question offers.
      #
      # The 👍 is the send button. Candidates, each completed at a time: a
      # whitelisted 👍 on option N picks it, with the same person's own
      # comments made before it as the note; a whitelisted 👍 on the person's
      # own comment answers in its words, outside the options; on a question
      # without options a whitelisted comment answers by itself. The earliest
      # wins. A comment without text (an image, say) answers nothing.
      #
      # Returns {answer: {text, pick, author, at, id} or nil, ignored: [{id,
      # author, why}]}, in time order; id names the signal (comment:<id> or
      # thumbs_up:<comment_id>:<by>) so each is noted once.
      def decide(signals, whitelist:, options:)
        allowed = whitelist.to_set { |w| w.downcase }
        comments = signals.select { |s| s["kind"] == "comment" }
        by_id = comments.to_h { |c| [c["id"], c] }
        ignored = []
        candidates = []
        timed(signals).each do |s|
          who = s["kind"] == "comment" ? s["author"] : s["by"]
          if s["kind"] == "comment"
            next if s["option"] # wf's own option comment: not a person's signal

            next ignored << note(s, who, NOT_WHITELISTED) unless allowed.include?(who.downcase)

            candidates << answer(s, s["text"], nil, s["id"]) if options.zero? && !blank?(s)
          elsif s["kind"] == "thumbs_up"
            on = by_id[s["comment_id"]] or next
            next ignored << note(s, who, NOT_WHITELISTED) unless allowed.include?(who.downcase)

            if on["option"]
              next unless on["option"].between?(1, options)

              candidates << answer(s, note_text(comments, who, s["at"]), on["option"], id(s))
            elsif on["author"].casecmp?(who)
              candidates << answer(s, on["text"], nil, on["id"]) unless blank?(on)
            else
              ignored << note(s, who, OTHERS_COMMENT)
            end
          end
        end
        # A later 👍 on the very comment that answered is not another answer.
        first, *later = candidates
        later.each { |c| ignored << { id: c[:id], author: c[:author], why: TAKEN, at: c[:at] } unless c[:on] == first[:on] }
        { answer: first&.except(:on), ignored: timed(ignored).map { |i| i.except(:at) } }
      end

      # Sorted by time, ties kept in the order given.
      def timed(list) = list.each_with_index.sort_by { |x, i| [Time.iso8601(x["at"] || x[:at]), i] }.map(&:first)

      def blank?(comment) = comment["text"].strip.empty?

      def id(signal)
        signal["kind"] == "comment" ? "comment:#{signal["id"]}" : "thumbs_up:#{signal["comment_id"]}:#{signal["by"].downcase}"
      end

      def note(signal, who, why) = { id: id(signal), author: who, why: why, at: signal["at"] }

      def answer(signal, text, pick, on)
        { text: text.to_s.strip, pick: pick, author: signal["author"] || signal["by"], at: signal["at"], id: id(signal), on: on }
      end

      # The same person's own comments, not options, made before the 👍.
      def note_text(comments, who, at)
        mine = comments.select { |c| !c["option"] && c["author"].casecmp?(who) && Time.iso8601(c["at"]) < Time.iso8601(at) }
        timed(mine).map { |c| c["text"].strip }.join("\n\n")
      end
    end
  end
end
