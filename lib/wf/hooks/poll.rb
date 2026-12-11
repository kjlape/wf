# frozen_string_literal: true

require "time"
require_relative "answers"
require_relative "kinds"
require_relative "outcome"

module Wf
  module Hooks
    # The poll phase of a pass (slice 03): one poll call for each protocol the
    # hook's open items are of, with every item of it, those the adapter says
    # are gone tracked no more; each item's
    # signals go through its kind's rules (Kinds::Kind#decide), and its answer
    # is recorded by its kind, with via {hook, author, url} (url: the remote
    # item's). One the kind can't record yet (a run that isn't live, O4) is
    # held on the item as pending until a pass can and the item is still open.
    # Until then each poll that reads the item decides it again, so it follows
    # what its author says now, and no one else's answer replaces it while it
    # stands; a poll that can't read it leaves it held, and nothing is signed.
    class Poll
      HELD = "an answer is already held"
      CLOSED = "its item is closed"
      DROPPED = format(Outcome::DROPPED, why: Answers::NOT_WHITELISTED)

      NOTHING_READ = Kinds::Reading.new(signals: [].freeze, posts: nil)

      # Answers recorded, and answers newly held, by this run.
      attr_reader :answered, :held

      # What the rules need of each kind of signal.
      THUMB = %w[key comment_id by at].freeze
      FIELDS = { "comment" => %w[key id author text at].freeze, "thumbs_up" => THUMB, "thumbs_down" => THUMB }.freeze

      # kinds: the pass's Kinds::Pass. failed: told each Failed: the poll's, or
      # an item's it could not read.
      def initialize(hook, state:, call:, kinds:, now:, failed:)
        @hook = hook
        @state = state
        @call = call
        @kinds = kinds
        @now = now
        @failed = failed
        @answered = 0
        @held = 0
      end

      # A failed poll is the hook failing, and leaves its items for the next
      # pass.
      def run
        tracked = @state.tracked.select { |_, item| @kinds.of(item) }
        readings = poll_all(tracked)
        readings.each { |key, reading| in_turn(tracked[key]) { |kind| item_pass(kind, key, tracked[key], reading) } }
        @state.items.each do |key, item|
          in_turn(item) { |kind| gone_pass(kind, key, item) } if item["gone_at"] && item["pending"]
        end
        self
      end

      private

      # Yields the item's kind, in its turn; an item of none is left alone.
      def in_turn(item)
        kind = @kinds.of(item) or return
        @kinds.turn(kind) { yield kind }
      end

      # The Reading by key of every item a poll could read. Each protocol has a
      # poll of its own, the lowest first, so one the adapter doesn't speak (it
      # went back to an older version) costs only that one's items. After one
      # times out there is no other.
      def poll_all(tracked)
        tracked.group_by { |_, item| @kinds.of(item).protocol }.sort.each_with_object({}) do |(protocol, items), read|
          read.update(poll(items.to_h, protocol))
        rescue Failed => e
          @failed.(e)
          break read if e.is_a?(TimedOut)
        end
      end

      # The Readings of one poll, of items of one protocol; an item the adapter
      # says is gone is noted.
      def poll(items, protocol)
        asked = items.filter_map { |key, item| in_turn(item) { |kind| request(kind, key, item, protocol) } }
        return {} if asked.empty?

        result = @call.call("poll", { items: asked }, protocol: protocol)
        raise Failed, "poll: no signals" unless result["signals"].is_a?(Array)

        unread = unread(result["errors"] || {}, items)
        gone = Array(result["gone"]) & items.keys
        gone.each { |key| @state.gone!(key, at: @now) }
        @state.save
        posts = result["posts"].is_a?(Hash) ? result["posts"] : {}
        closed = Array(result["closed"])
        by_key(result["signals"], asked.map { |a| a[:key] } - gone - unread).to_h do |key, signals|
          [key, Kinds::Reading.new(signals: first_seen(items[key], signals), posts: posts[key],
                                   closed: closed.include?(key))]
        end
      end

      # The item as a poll at its protocol asks for it.
      def request(kind, key, item, protocol)
        asked = { key: key, ref: item["ref"] }
        protocol > 1 ? { **asked, kind: kind.name, **kind.poll_fields(key, item) } : asked
      end

      # The keys of the items the adapter could not read (errors, key =>
      # message): the hook is failing with the first's message.
      def unread(errors, items)
        raise Failed, "poll: errors is not an object" unless errors.is_a?(Hash)

        errors = errors.slice(*items.keys)
        errors.first(1).each { |_, message| @failed.(Refused.new(message.to_s.lines.first.to_s.strip)) }
        errors.keys
      end

      # An item with a signal the rules can't read is not read.
      def by_key(signals, keys)
        keys.to_h { |key| [key, []] }.tap do |read|
          signals.each do |signal|
            good = checked(signal) and read[good["key"]]&.push(good)
          rescue Failed => e
            @failed.(e)
            read.delete(signal["key"]) if signal.is_a?(Hash)
          end
        end
      end

      # The signal, for the rules; nil for one from nobody (a deleted or
      # system account has no identity) or of a kind this wf does not know. One
      # the rules can't read is the adapter's fault: the hook is failing,
      # rather than wf guess.
      def checked(signal)
        raise ArgumentError unless signal.is_a?(Hash)
        return unless (names = FIELDS[signal["kind"]])

        signal = signal.merge("text" => signal["text"] || "", "author" => signal["author"] || (signal["option"] && ""))
        return if signal["kind"] == "comment" ? signal["author"].nil? : signal["by"].nil?
        raise ArgumentError unless names.all? { |n| signal[n].is_a?(String) } && [nil, Integer].any? { |c| c === signal["option"] }

        Time.iso8601(signal["at"])
        signal
      rescue ArgumentError
        raise Failed, "poll: not a signal: #{JSON.generate(signal)[0, 80]}"
      end

      # A 👍 or 👎 the adapter timed by its poll (at_is_poll_time) keeps the first at
      # wf saw for it; one no longer reported is forgotten.
      def first_seen(item, signals)
        seen = item["first_seen"] || {}
        kept = {}
        signals = signals.map do |s|
          next s unless s["kind"] != "comment" && s["at_is_poll_time"]

          id = "#{s["comment_id"]} #{Hooks.fold(s["by"])}"
          id += " down" if s["kind"] == "thumbs_down"
          s.merge("at" => kept[id] = seen[id] || s["at"])
        end
        kept.empty? ? item.delete("first_seen") : item["first_seen"] = kept
        signals
      end

      # One item's signals: the ignored ones noted, its answer recorded, held
      # or noted; one held before that they no longer give is dropped. A held
      # answer whose item ended stays held, for the close phase (05). On one
      # that's closed on the service nothing answers: wf may have closed it, and
      # have forgotten that as its state was put back.
      def item_pass(kind, key, item, reading)
        target = kind.open(key, item) or return
        held = item["pending"]
        decided = kind.decide(reading.signals, target,
                              held: held && { author: held.dig("via", "author"), since: held["since"] || held["at"] })
        decided[:ignored].each { |i| note(key, i[:id], i[:author], held && i[:why] == Answers::TAKEN ? HELD : i[:why]) }
        answer = decided[:answer] or return item.delete("pending")
        if reading.closed
          item.delete("pending")
          return note(key, answer[:id], answer[:author], CLOSED)
        end
        return note_late(kind, key, target, answer) unless target.open || held

        via = { "hook" => @hook.name, "author" => answer[:author], "url" => item["url"] }
        said = { "text" => answer[:text], "pick" => answer[:pick], "via" => via, "at" => answer[:at],
                 "since" => decided[:since] }
        target.open ? record(kind, key, item, said, reading, answer[:id]) : hold(item, said)
      end

      # An answer held on an item since gone, which will have no signals ever
      # again: recorded or held on as it is, if its author still counts.
      def gone_pass(kind, key, item)
        held = item["pending"]
        author = held.dig("via", "author")
        unless @hook.whitelist.any? { |w| Hooks.same_name?(w, author) }
          item.delete("pending")
          return note(key, "pending", author, DROPPED)
        end

        record(kind, key, item, held, NOTHING_READ, "pending") if kind.open(key, item)&.open
      end

      def note_late(kind, key, target, answer)
        why = kind.late(key, target, answer) and note(key, answer[:id], answer[:author], why)
      end

      # Has the kind record the answer, or holds it on the item. A refusal is
      # noted.
      def record(kind, key, item, held, reading, id)
        result = kind.record(key, item, held, reading)
        return if result.nil?
        return hold(item, held) if result == :hold

        item.delete("pending")
        @state.save
        return @answered += 1 if result == :recorded

        note(key, id, held.dig("via", "author"), result)
      end

      def hold(item, held)
        @held += 1 unless item["pending"]
        item["pending"] = held
      end

      def note(key, id, author, why) = @state.noted?(key, id) || @state.ignore!(key, id, author: author, why: why, at: @now)
    end
  end
end
