# frozen_string_literal: true

require_relative "../store"
require_relative "../stores"
require_relative "../projects"
require_relative "../views/support"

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
      # it say now (PROTOCOL.md), or nil; closed: whether it's closed there.
      Reading = Data.define(:signals, :posts, :closed) do
        def initialize(closed: false, **rest) = super
      end

      # Built anew for each pass. Keys and items are the state's (State#items).
      # A kind that raises fails the hook and sits the rest of the pass out.
      class Kind
        # key: the owner key. state: the hook's, locked. refuse: called with a
        # key and why for what can't be read, shown as not forwarded. tell:
        # called with a line for the machine's output alone.
        def initialize(hook, env:, clock:, key:, state:, refuse: ->(_key, _why) {}, tell: ->(_line) {})
          @hook = hook
          @env = env
          @clock = clock
          @key = key
          @state = state
          @refuse = refuse
          @tell = tell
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

        # The adapter refused it, leaving nothing on the service.
        def refused(_outgoing) = nil

        # An item has gone out, as outgoing: what more to keep on it. Refused,
        # if it isn't to count as out after all.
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

        # Whether the hook sends this kind.
        def sent_by_hook? = @hook.sends.include?(sends)

        private

        # For a kind whose items are each about one event of a run. The key is
        # <run>:<seq>@<project>, the event's, or <run>:<seq>.<n>@<project> for an
        # nth item about it; these are <run>:<seq>, which is the event's id, and
        # <run>.
        def id_of(key) = key.split("@", 2).first.sub(/(:\d+)\.\d+\z/, '\1')
        def run_of(key) = id_of(key).split(":", 2).first

        def store_of(item) = Store.new(item["root"], clock: @clock)

        # The block's lists for each project on the machine, as one: given its
        # store, its label and its live runs (#live_runs). A project wf can't
        # read has none.
        def each_project
          stores = Stores.machine(env: @env, clock: @clock)
          stores.roots.flat_map do |r|
            project = stores.label_of(r)
            yield r.store, project, live_runs(r.store, project)
          rescue SystemCallError
            []
          end
        end

        # The live runs as Views.load_runs loads them, without those whose log
        # can't be read: nothing of such a run is forwarded.
        def live_runs(store, project)
          store.live_runs.filter_map do |run|
            Views.load_run(store, run)
          rescue StandardError => e
            @refuse.("#{run}@#{project}", "cannot read run #{run}: #{Hooks.reason(e)}")
            nil
          end
        end

        # Whether it is out, under its key or (should a duplicate project name
        # renumber its label, or the root be listed by another of its paths)
        # its root and <run>:<seq>.
        def out_already?(outgoing, items)
          items.key?(outgoing.key) || items.any? do |key, item|
            id_of(key) == id_of(outgoing.key) && Projects.same_root?(item["root"], outgoing.root)
          end
        end

        # An item keeps the path its project's root was listed under when it
        # went out. A root can have two (a state directory mounted twice,
        # Projects.same_root?), and that one may be gone: an item whose run has
        # no log there takes the path of the one listed root, its directory of
        # the same name, whose run has the item's event, of this type. Without
        # it the item could go out again under the other path, and its answer
        # be lost.
        def follow_roots(items, type)
          roots = nil
          items.each do |key, item|
            next if item["closed_at"] || File.exist?(store_of(item).events_path(run_of(key)))

            roots ||= Stores.machine(env: @env, clock: @clock).roots
            found = roots.select do |r|
              File.basename(r.store.root) == File.basename(item["root"]) && event_in?(r.store, key, type)
            end
            item["root"] = found.first.store.root if found.one?
          end
        end

        # Whether the key's event, of this type, is in its run's log in store.
        def event_in?(store, key, type)
          store.events(run_of(key)).any? { |e| e["id"] == id_of(key) && e["type"] == type }
        rescue StandardError
          false # can't be read now; the next pass tries again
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
require_relative "kinds/step"
require_relative "kinds/trust"

module Wf
  module Hooks
    module Kinds
      ALL = [Question, Step, Trust].freeze
    end
  end
end
