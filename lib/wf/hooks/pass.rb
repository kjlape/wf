# frozen_string_literal: true

require_relative "kinds"

module Wf
  module Hooks
    # One pass of one hook (P5), under the hook's state lock: forward what each
    # kind (Kinds) has to send, update what is open, then poll (Poll), then
    # close (Close). What is about one kind alone is the kind's. The state is saved after each
    # forward, recorded answer and close, so a pass killed under way keeps
    # them. A failed call does not stop the pass: its other items and phases
    # have their turn, so one bad item can't wedge the hook, and the first
    # failure makes the hook failing at the end; a pass without one clears
    # that. After a call times out, its verb is tried no more in the pass.
    # An item the adapter refuses ({error} for forward) is only not
    # forwarded: the hook is not failing for it, and the next pass tries again.
    class Pass
      # Why an item isn't forwarded that is too long even as its kind says
      # instead.
      TOO_LONG = "too long to show"

      # What the pass did: {"forwarded" => n, ...}, in the order #did says it.
      # answered: answers recorded in this pass; held: those newly held in it.
      attr_reader :counts

      # key: the owner key. call: Call.call by default (tests pass a
      # stand-in); it is told a protocol only when that isn't 1. kinds: the
      # classes of what is sent.
      def initialize(hook, env:, clock:, key:, timeout: 60, bundled: BUNDLED, call: Call.method(:call), kinds: Kinds::ALL)
        @hook = hook
        @env = env
        @clock = clock
        @key = key
        @kind_classes = kinds
        @call = lambda do |verb, body, protocol: 1|
          at = protocol == 1 ? {} : { protocol: protocol }
          call.call(hook, verb, body, env: env, timeout: timeout, bundled: bundled, **at)
        end
        @counts = { "forwarded" => 0, "answered" => 0, "held" => 0, "closed" => 0 }
        @refused = {}
        @told = []
      end

      # Raises the pass's first Failed, or any error it did not foresee (which
      # stops it), after recording it on the hook's state.
      def run
        State.with(@hook.name, @env) do |state|
          @state = state
          phases
          settle
        end
        raise @failure if @failure

        self
      end

      # The counts above 0, and the one always said, as "forwarded 1, closed 1";
      # then what the kinds told, each after a "; ".
      def did(always: nil)
        counts = @counts.select { |what, n| n.positive? || what == always }.map { |what, n| "#{what} #{n}" }.join(", ")
        [counts, *@told.uniq].reject(&:empty?).join("; ")
      end

      # This pass's reasons for not forwarding something, each once.
      def not_forwarded = @refused.values.uniq

      private

      def phases
        @kinds = Kinds.for_pass(@hook, list: @kind_classes, env: @env, clock: @clock, key: @key, state: @state,
                                       refuse: ->(key, why) { @refused[key] = why },
                                       tell: ->(line) { @told << line }, failed: method(:failed))
        @kinds.each { |kind| kind.follow(@state.items.filter { |_, item| Kinds.name_of(item) == kind.name }) }
        forward
        update
        polled = Poll.new(@hook, state: @state, call: @call, kinds: @kinds, now: now, failed: method(:failed)).run
        @counts.update("answered" => polled.answered, "held" => polled.held)
        @counts["closed"] = Close.new(@hook, state: @state, call: @call, clock: @clock, now: now, failed: method(:failed),
                                             kinds: @kinds).run.closed
      rescue StandardError => e
        failed(e)
      end

      # The pass's first failure is the hook's reason.
      def failed(error) = @failure ||= error

      def settle
        return @state.failed!(Hooks.reason(@failure), now) if @failure

        @state.polled!(now)
        @state.ok!
      end

      def now = @clock.now.utc.iso8601

      # Everything that should be out and isn't goes out once; the remote item
      # it returns is kept. What the adapter refuses is noted in the state's
      # not_forwarded, which this pass replaces whole unless a call timed out
      # or a kind could not say all it has.
      def forward
        @kinds.each do |kind|
          next unless kind.sent_by_hook?

          kind.outgoing.each do |outgoing|
            send_out(kind, outgoing) unless kind.sent?(outgoing, @state.out)
          rescue Refused => e
            @refused[outgoing.key] = e.message
            kind.refused(outgoing) unless e.ref
          rescue Failed => e
            failed(e)
            return if e.is_a?(TimedOut)
          end
        end
        @state.not_forwarded = @refused if @kinds.all_in?
      end

      def send_out(kind, outgoing)
        result = call_forward(kind, outgoing)
        if (other = kind.instead(outgoing, result))
          outgoing = other
          result = call_forward(kind, outgoing)
        end
        raise Refused, TOO_LONG if result["too_long"] # no item, so nothing to poll or close

        item = @state.forwarded!(outgoing.key, kind: kind.name, root: outgoing.root, ref: result["ref"], url: result["url"], at: now)
        @counts["forwarded"] += 1
        kind.forwarded(outgoing, item, result)
      ensure
        @state.save if item
      end

      # One that fails may leave an unfinished item, kept so it is closed if it
      # never goes out whole.
      def call_forward(kind, outgoing)
        @call.call("forward", outgoing.body, protocol: kind.protocol)
      rescue Failed => e
        if e.ref
          @state.unfinished!(outgoing.key, kind: kind.name, root: outgoing.root, ref: e.ref, url: e.url, at: now)
          @state.save
        end
        raise
      end

      # The kinds' further calls for what is open. A failed one is the hook
      # failing; the item's others wait for the next pass.
      def update
        timed_out = []
        @state.tracked.each do |key, item|
          kind = @kinds.of(item) or next
          @kinds.turn(kind) { update_item(kind, key, item, timed_out) }
        end
      end

      def update_item(kind, key, item, timed_out)
        kind.update(key, item).each do |verb, body, done|
          return if timed_out.include?(verb)

          result = @call.call(verb, body, protocol: kind.protocol)
          gone = result["gone"] == true
          gone ? @state.gone!(key, at: now) : done.call(result)
          @state.save
          return if gone
        rescue Failed => e
          failed(e)
          timed_out << verb if e.is_a?(TimedOut)
          return
        end
      end
    end
  end
end
