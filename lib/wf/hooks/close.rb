# frozen_string_literal: true

require_relative "kinds"

module Wf
  module Hooks
    # The close phase of a pass (slice 05): one close call for each open item
    # that has ended, as its kind says. A closed item is polled no more; nor is
    # one the adapter says is gone. An answer still held on it is dropped and
    # noted.
    class Close
      attr_reader :closed

      # kinds: the pass's Kinds::Pass. failed: told each Failed call.
      def initialize(hook, state:, call:, clock:, now:, failed:, kinds: nil)
        @state = state
        @call = call
        @kinds = kinds || Kinds.for_pass(hook, env: nil, clock: clock, key: nil, state: state, failed: failed)
        @now = now
        @failed = failed
        @closed = 0
      end

      # A failed close is the hook failing; the other items have their turn,
      # unless it timed out, and the next pass tries it again.
      def run
        @state.items.reject { |_, item| item["closed_at"] }.each do |key, item|
          kind = @kinds.of(item) or next
          outcome = @kinds.turn(kind) { kind.ended(key, item) } or next
          next drop_held(key, item, outcome) if item["gone_at"]

          body = { item: { key: key, ref: item["ref"] }, outcome: { kind: outcome.kind, text: outcome.text } }
          result = @call.call("close", body, protocol: kind.protocol)
          drop_held(key, item, outcome)
          gone = result["gone"] == true
          gone ? @state.gone!(key, at: @now) : @state.closed!(key, at: @now)
          @state.save
          @closed += 1 unless gone
        rescue Failed => e
          @failed.(e)
          break if e.is_a?(TimedOut)
        end
        self
      end

      private

      # Not noted when it is the very answer recorded, by a pass cut short
      # before it wrote the state.
      def drop_held(key, item, outcome)
        held = item.delete("pending") or return
        via = held["via"]
        return if outcome.via&.values_at(:hook, :author) == via.values_at("hook", "author")

        @state.ignore!(key, "pending", author: via["author"], why: outcome.dropped, at: @now)
      end
    end
  end
end
