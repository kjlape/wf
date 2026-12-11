# frozen_string_literal: true

require "time"
require_relative "../store"
require_relative "../signatures"
require_relative "../actions/reply"
require_relative "answers"

module Wf
  module Hooks
    # The poll phase of a pass (slice 03): one poll call with every open item
    # of the hook, those the adapter says are gone tracked no more; each item's signals go through Answers, and its answer is
    # recorded with Actions::Reply as the owner's, signed with the owner key,
    # with via {hook, author, url} (url: the remote item's). An answer to a
    # run that isn't live is held on the item as pending and recorded on a
    # later pass once the run is live and the question still open (O4).
    class Poll
      ANSWERED = "the question was already answered"
      CLOSED = "the question was already closed"
      HELD = "an answer is already held"

      # Answers recorded, and answers newly held, by this run.
      attr_reader :answered, :held

      def initialize(hook, state:, call:, clock:, key:, now:)
        @hook = hook
        @state = state
        @call = call
        @clock = clock
        @key = key
        @now = now
        @answered = 0
        @held = 0
      end

      # A refused poll ({error}) is the hook failing: Refused propagates.
      def run
        tracked = @state.tracked
        held = @state.items.select { |_, item| item["gone_at"] && item["pending"] }
        signals = tracked.empty? ? {} : poll(tracked)
        { **tracked, **held }.each { |key, item| item_pass(key, item, first_seen(item, signals.fetch(key, []))) }
        self
      end

      private

      # The items' signals by key; an item the adapter says is gone is noted.
      def poll(items)
        result = @call.call("poll", { items: items.map { |key, item| { key: key, ref: item["ref"] } } })
        signals = Array(result["signals"]).filter_map { |s| checked(s) }.group_by { |s| s["key"] }
        (Array(result["gone"]) & items.keys).each { |key| @state.gone!(key, at: @now) }
        @state.save
        signals
      end

      # The signal, for the rules; nil for one from nobody (a deleted or
      # system account has no identity) or of a kind this wf does not know. One
      # the rules can't read is the adapter's fault: the hook fails, rather
      # than wf guess.
      def checked(signal)
        fields = { "comment" => %w[key id author text at], "thumbs_up" => %w[key comment_id by at] }
        raise ArgumentError unless signal.is_a?(Hash)
        return unless (names = fields[signal["kind"]])

        signal = signal.merge("text" => signal["text"] || "", "author" => signal["author"] || (signal["option"] && ""))
        return if signal["kind"] == "comment" ? signal["author"].nil? : signal["by"].nil?
        raise ArgumentError unless names.all? { |n| signal[n].is_a?(String) } && [nil, Integer].any? { |c| c === signal["option"] }

        Time.iso8601(signal["at"])
        signal
      rescue ArgumentError
        raise Failed, "poll: not a signal: #{JSON.generate(signal)[0, 80]}"
      end

      # A 👍 the adapter timed by its poll (at_is_poll_time) keeps the first at
      # wf saw for it; one no longer reported is forgotten.
      def first_seen(item, signals)
        seen = item["first_seen"] || {}
        kept = {}
        signals = signals.map do |s|
          next s unless s["kind"] == "thumbs_up" && s["at_is_poll_time"]

          id = "#{s["comment_id"]} #{s["by"].downcase}"
          s.merge("at" => kept[id] = seen[id] || s["at"])
        end
        kept.empty? ? item.delete("first_seen") : item["first_seen"] = kept
        signals
      end

      # One item's signals: the ignored ones noted, its answer recorded, held
      # or noted. A question neither open nor the last one closed (its log is
      # gone, or it ended a while ago) is left for the close phase (05).
      def item_pass(key, item, signals)
        id = key.split("@", 2).first
        run = id.split(":", 2).first
        store = Store.new(item["root"], clock: @clock)
        projected = Signatures.project(store.events(run))
        question = [projected.question, projected.closed_question].compact.find { |q| q[:id] == id } or return

        decided = Answers.decide(signals, whitelist: @hook.whitelist, options: question[:options].size)
        answer = decided[:answer]
        answerable = projected.question.equal?(question) && !question[:answer_seq]
        held = item["pending"]
        if held
          note_held(key, held, decided)
          record(store, run, key, item, held, "pending") if answerable
        else
          decided[:ignored].each { |i| note(key, i[:id], i[:author], i[:why]) }
          return unless answer
          return note_late(key, question, answer) unless answerable

          via = { "hook" => @hook.name, "author" => answer[:author], "url" => item["url"] }
          record(store, run, key, item, { "text" => answer[:text], "pick" => answer[:pick], "via" => via, "at" => answer[:at] },
                 answer[:id])
        end
      rescue Store::Error, SystemCallError
        nil # the run's log can't be read now; the next pass tries again
      end

      # While an answer is held, any other one is noted.
      def note_held(key, held, decided)
        decided[:ignored].each { |i| note(key, i[:id], i[:author], i[:why] == Answers::TAKEN ? HELD : i[:why]) }
        answer = decided[:answer] or return
        note(key, answer[:id], answer[:author], HELD) unless [answer[:author], answer[:at]] == [held.dig("via", "author"), held["at"]]
      end

      # An answer to a question already answered or closed is noted, unless it
      # is the one this hook recorded, still reported by the service.
      def note_late(key, question, answer)
        via = question[:via] || {}
        return if [via[:hook], via[:author]] == [@hook.name, answer[:author]]

        note(key, answer[:id], answer[:author], question[:answer_seq] ? ANSWERED : CLOSED)
      end

      # Records the answer if its run is live, else holds it on the item. A
      # refusal is noted by its first line, unless the run just stopped.
      def record(store, run, key, item, held, id)
        return hold(item, held) unless store.live?(run)

        result = Actions::Reply.call(store: store, run: run, text: held["text"], key: @key, pick: held["pick"],
                                     via: held["via"], question: key.split("@", 2).first)
        refused = result.is_a?(Actions::Reply::Rejected)
        return hold(item, held) if refused && !store.live?(run)

        item.delete("pending")
        @state.save
        return @answered += 1 unless refused

        note(key, id, held.dig("via", "author"), result.message.lines.first.strip)
      end

      def hold(item, held)
        @held += 1 unless item["pending"]
        item["pending"] = held
      end

      def note(key, id, author, why) = @state.noted?(key, id) || @state.ignore!(key, id, author: author, why: why, at: @now)
    end
  end
end
