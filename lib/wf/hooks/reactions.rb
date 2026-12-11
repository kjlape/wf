# frozen_string_literal: true

require "time"
require_relative "answers"

module Wf
  module Hooks
    # What's said on a trust request (cycle trust-and-step-hooks 14): the
    # earliest whitelisted 👍 or 👎 on its one comment that asks for it (the
    # one signalled with "react": true). Nothing else answers. Pure.
    module Reactions
      APPROVE = "approve"
      DECLINE = "decline"
      PICKS = { "thumbs_up" => APPROVE, "thumbs_down" => DECLINE }.freeze
      ELSEWHERE = %(only a 👍 or 👎 on "React here" counts)

      module_function

      # signals, whitelist, held and what's returned: as Answers.decide's, the
      # answer's pick being APPROVE or DECLINE. A held one follows its author's
      # latest choice. Of two at one time the 👎 counts. Names match ignoring
      # the case of ASCII letters alone: other foldings make two names one.
      def decide(signals, whitelist:, held: nil)
        counts = whitelist.to_set { |name| fold(name) }
        given = Answers.timed(signals.select { |s| PICKS.key?(s["kind"]) })
        ours, others = given.partition { |s| counts.include?(fold(s["by"])) }
        react = react_comment(signals)
        on, elsewhere = ours.partition { |s| react && s["comment_id"] == react }
        ignored = given.filter_map do |s|
          next note(s, Answers::NOT_WHITELISTED) if others.include?(s)

          note(s, ELSEWHERE) if elsewhere.include?(s)
        end
        chosen, since = choose(on, held)
        { answer: chosen && answer(chosen), ignored: ignored, since: since }
      end

      # The id of the comment that counts; nil unless there's exactly one.
      def react_comment(signals)
        ids = signals.select { |s| s["kind"] == "comment" && s["react"] == true }.map { |s| s["id"] }.uniq
        ids.first if ids.one?
      end

      # [the reaction that answers, its hold's since] of those that count.
      def choose(on, held)
        by = ->(author) { on.select { |s| fold(s["by"]) == fold(author) } }
        mine = held ? by.(held[:author]) : []
        unless mine.empty?
          newer = mine.select { |s| time(s) > Time.iso8601(held[:since]) }.max_by { |s| [time(s), down?(s) ? 1 : 0] }
          return [newer || first(mine), held[:since]]
        end

        chosen = first(on) or return
        [chosen, by.(chosen["by"]).max_by { |s| time(s) }["at"]]
      end

      def first(reactions) = reactions.min_by { |s| [time(s), down?(s) ? 0 : 1, id(s)] }
      def time(signal) = Time.iso8601(signal["at"])
      def down?(signal) = PICKS[signal["kind"]] == DECLINE
      def fold(name) = name.downcase(:ascii)
      def id(signal) = "#{signal["kind"]}:#{signal["comment_id"]}:#{fold(signal["by"])}"
      def note(signal, why) = { id: id(signal), author: signal["by"], why: why }
      def answer(signal) = { text: "", pick: PICKS[signal["kind"]], author: signal["by"], at: signal["at"], id: id(signal) }
    end
  end
end
