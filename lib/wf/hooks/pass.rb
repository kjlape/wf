# frozen_string_literal: true

require_relative "../stores"
require_relative "../views/support"

module Wf
  module Hooks
    # One pass of one hook (P5), under the hook's state lock: forward, then
    # poll (Poll), then close (Close). Each phase is its own method or
    # file, so the pass gains one call per phase. The state is saved after each
    # forward, recorded answer and close, so a pass killed under way keeps
    # them. A failed call does not stop the pass: its other items and phases
    # have their turn, so one bad item can't wedge the hook, and the first
    # failure makes the hook failing at the end; a pass without one clears
    # that. After a call times out, its verb is tried no more in the pass.
    # A question the adapter refuses ({error} for forward) is only not
    # forwarded: the hook is not failing for it, and the next pass tries again.
    class Pass
      # What the pass did: {"forwarded" => n, ...}, in the order #did says it.
      # answered: answers recorded in this pass; held: those newly held in it.
      attr_reader :counts

      # key: the owner key; only questions of runs bound to it go out.
      # call: Call.call by default (tests pass a stand-in).
      def initialize(hook, env:, clock:, key:, timeout: 60, bundled: BUNDLED, call: Call.method(:call))
        @hook = hook
        @env = env
        @clock = clock
        @key = key
        @call = ->(verb, body) { call.call(hook, verb, body, env: env, timeout: timeout, bundled: bundled) }
        @counts = { "forwarded" => 0, "answered" => 0, "held" => 0, "closed" => 0 }
        @refused = {}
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

      # The counts above 0, and the one always said, as "forwarded 1, closed 1".
      def did(always: nil)
        @counts.select { |what, n| n.positive? || what == always }.map { |what, n| "#{what} #{n}" }.join(", ")
      end

      # This pass's reasons for not forwarding a question, each once.
      def not_forwarded = @refused.values.uniq

      private

      def phases
        follow_roots
        forward
        polled = Poll.new(@hook, state: @state, call: @call, clock: @clock, key: @key, now: now, failed: method(:failed)).run
        @counts.update("answered" => polled.answered, "held" => polled.held)
        @counts["closed"] = Close.new(@hook, state: @state, call: @call, clock: @clock, now: now, failed: method(:failed)).run.closed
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

      # An item keeps the path its project's root was listed under when it
      # went out. A root can have two (a state directory mounted twice,
      # Projects.same_root?), and that one may be gone: an item whose run has
      # no log there takes the path of the one listed root, its directory of
      # the same name, whose run asked that question. Without it the question
      # could go out again under the other path, and its answer be lost.
      def follow_roots
        roots = nil
        @state.items.each do |key, item|
          id = key.split("@", 2).first
          next if item["closed_at"] || File.exist?(Store.new(item["root"], clock: @clock).events_path(id.split(":", 2).first))

          roots ||= Stores.machine(env: @env, clock: @clock).roots
          found = roots.select do |r|
            File.basename(r.store.root) == File.basename(item["root"]) && asked_in?(r.store, id)
          end
          item["root"] = found.first.store.root if found.one?
        end
      end

      # Whether the question is in its run's log in store.
      def asked_in?(store, id)
        store.events(id.split(":", 2).first).any? { |e| e["id"] == id && e["type"] == "question.asked" }
      rescue StandardError
        false # can't be read now; the next pass tries again
      end

      # Every open question of the owner on this machine not yet forwarded
      # goes out once; the remote item it returns is kept. A question the
      # adapter refuses is noted in the state's not_forwarded, which this pass
      # replaces whole unless a call timed out.
      def forward
        timed_out = false
        open_questions.each do |root, key, question|
          next if forwarded?(root, key)

          result = @call.call("forward", { question: question })
          @state.forwarded!(key, root: root, ref: result["ref"], url: result["url"], at: now)
          @state.save
          @counts["forwarded"] += 1
        rescue Refused => e
          @refused[key] = e.message
        rescue Failed => e
          failed(e)
          timed_out = e.is_a?(TimedOut) and break
        end
        @state.not_forwarded = @refused unless timed_out
      end

      # A question once forwarded, under its key or (should a duplicate
      # project name renumber its label, or the root be listed by another of
      # its paths) its root and <run>:<seq>.
      def forwarded?(root, key)
        local = key.split("@", 2).first
        @state.items.key?(key) || @state.items.any? do |k, v|
          k.split("@", 2).first == local && Projects.same_root?(v["root"], root)
        end
      end

      # [root, key, question] for every live run's open question bound to the
      # owner key, in every project on the machine (pitch: asked entries only).
      # A project wf can't read has none.
      def open_questions
        stores = Stores.machine(env: @env, clock: @clock)
        stores.roots.flat_map do |r|
          project = stores.label_of(r)
          runs = live_runs(r.store, project)
          workflows = runs.to_h { |run, _, s, _| [run, s.workflow] }
          Views.asked_of_owner(r.store, runs).select { |a| a.bound_key_id == @key.key_id }.map do |a|
            key = "#{a.run}:#{a.seq}@#{project}"
            [r.store.root, key, { key: key, project: project, run: a.run, seq: a.seq, workflow: workflows[a.run],
                                  step: a.step, role: a.role, text: a.question.scrub, options: a.options,
                                  asked_at: a.asked_at }]
          end
        rescue SystemCallError
          []
        end
      end

      # The live runs as Views.load_runs loads them, without those whose log
      # can't be read: such a run's question is not forwarded.
      def live_runs(store, project)
        store.live_runs.filter_map do |run|
          Views.load_run(store, run)
        rescue StandardError => e
          @refused["#{run}@#{project}"] = "cannot read run #{run}: #{Hooks.reason(e)}"
          nil
        end
      end
    end
  end
end
