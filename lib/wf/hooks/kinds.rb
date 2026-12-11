# frozen_string_literal: true

module Wf
  module Hooks
    # The kinds of thing a hook sends. A pass takes each one through the same
    # phases and knows only Kind's interface. To add one: a file in kinds/, and
    # its line in ALL, below.
    module Kinds
      # An item that should be out now. root: its project's state root; body:
      # the forward request's fields besides protocol, verb and hook.
      Outgoing = Data.define(:root, :key, :body)

      # What an item's signals are for. open: whether it can be answered;
      # options: how many it offers; about: whatever its kind wants in #late.
      Target = Data.define(:open, :options, :about) do
        def initialize(open:, options:, about: nil) = super
      end

      # Everything one poll said about an item. posts: what wf's own posts on
      # it say now (PROTOCOL.md), or nil.
      Reading = Data.define(:signals, :posts)

      # Built anew for each pass. Keys and items are the state's (State#items).
      # A kind that raises fails the hook and sits the rest of the pass out.
      class Kind
        # key: the owner key. state: the hook's, locked. refuse: called with a
        # key and why for what can't be read, shown as not forwarded.
        def initialize(hook, env:, clock:, key:, state:, refuse: ->(_key, _why) {})
          @hook = hook
          @env = env
          @clock = clock
          @key = key
          @state = state
          @refuse = refuse
        end

        # The item's `kind` in the state; the word in the hook's `sends` that
        # turns it on; the protocol version its calls are made at.
        def name = raise(NotImplementedError)
        def sends = raise(NotImplementedError)
        def protocol = raise(NotImplementedError)

        # Every Outgoing that should be out now, and whether one is already.
        def outgoing = raise(NotImplementedError)
        def sent?(_outgoing, _items) = raise(NotImplementedError)

        # The Outgoing to forward at once in place of one the adapter gave
        # this result for (such as {too_long}), or nil: it went out.
        def instead(_outgoing, _result) = nil

        # An item has gone out, as outgoing: what more to keep on it.
        def forwarded(_outgoing, _item, _result) = nil

        # Repairs items (this kind's, key => item) whose project moved.
        def follow(_items) = nil

        # Further calls for an open item: [[verb, body, ->(result) { }]], in
        # order. The result of one that says the item is gone isn't passed on.
        def update(_key, _item) = []

        # The item's fields in a poll at version 2 besides key, ref and kind.
        def poll_fields(_key, _item) = {}

        # The item's Target, or nil when that can't be told now (the item is
        # left alone).
        def open(_key, _item) = raise(NotImplementedError)

        # As Answers.decide, of an item's signals.
        def decide(_signals, _target, held:) = raise(NotImplementedError)

        # Acts on an answer, {text, pick, via, at, since}: :recorded, :hold
        # (asked again each pass until it is), the refusal to note, or nil when
        # that can't be told now.
        def record(_key, _item, _said, _reading) = raise(NotImplementedError)

        # The note for an answer that came too late, or nil for none.
        def late(_key, _target, _answer) = nil

        # An Outcome::Ended, or nil while the item is open.
        def ended(_key, _item) = raise(NotImplementedError)

        # Whether the hook sends this kind. (Questions, when it doesn't say.)
        def sent_by_hook?
          words = @hook.sends if @hook.respond_to?(:sends)
          (words || %w[questions]).include?(sends)
        end
      end

      # The kinds of one pass. Each has its turns until it raises: that is the
      # hook failing, but the other kinds go on.
      class Pass
        # failed: told each error.
        def initialize(kinds, failed:)
          @kinds = kinds
          @failed = failed
          @out = []
        end

        # Each kind not out, in a turn.
        def each = @kinds.each { |kind| turn(kind) { yield kind } }

        # The item's kind; nil for one out, or one this wf does not know.
        def of(item)
          kind = @kinds.find { |k| k.name == Kinds.name_of(item) }
          kind unless @out.include?(kind)
        end

        # The block's value; nil when the kind is out or goes out in it.
        def turn(kind)
          yield unless @out.include?(kind)
        rescue StandardError => e
          @out << kind
          @failed.(e)
          nil
        end

        def all_in? = @out.empty?
      end

      # The list's kinds, built for one pass of the hook.
      def self.for_pass(hook, failed:, list: ALL, **opts) = Pass.new(list.map { |k| k.new(hook, **opts) }, failed: failed)

      # An item with no kind is a question: the only kind there was when its
      # state file was written.
      def self.name_of(item) = item["kind"] || Question::NAME
    end
  end
end

require_relative "kinds/question"

module Wf
  module Hooks
    module Kinds
      ALL = [Question].freeze
    end
  end
end
