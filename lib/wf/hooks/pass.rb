# frozen_string_literal: true

require_relative "../stores"
require_relative "../views/support"

module Wf
  module Hooks
    # One pass of one hook (P5), under the hook's state lock: forward, then
    # (slice 03) poll, then (slice 05) close. Each phase is its own method or
    # file, so the pass gains one call per phase. A failed call stops the pass
    # and makes the hook failing; a pass that ends with no error clears that.
    class Pass
      attr_reader :forwarded

      # key: the owner key; only questions of runs bound to it go out.
      # call: Call.call by default (tests pass a stand-in).
      def initialize(hook, env:, clock:, key:, timeout: 60, bundled: BUNDLED, call: Call.method(:call))
        @hook = hook
        @env = env
        @clock = clock
        @key = key
        @call = ->(verb, body) { call.call(hook, verb, body, env: env, timeout: timeout, bundled: bundled) }
        @forwarded = 0
      end

      # Raises Failed after recording it on the hook's state.
      def run
        failure = nil
        State.with(@hook.name, @env) do |state|
          @state = state
          @error = nil
          forward
          state.polled!(now)
          @error ? state.failed!(@error, now) : state.ok!
        rescue Failed => e
          failure = e
          state.failed!(e.message, now)
        end
        raise failure if failure

        self
      end

      # The error a question's {error} left on the hook, though the pass ran on.
      def error = @state&.error

      private

      def now = @clock.now.utc.iso8601

      # Every open question of the owner on this machine not yet forwarded
      # goes out once; the remote item it returns is kept. An {error} for one
      # question is the hook's error and the pass goes on with the others.
      def forward
        open_questions.each do |root, key, question|
          next if forwarded?(root, key)

          result = @call.call("forward", { question: question })
          @state.forwarded!(key, root: root, ref: result["ref"], url: result["url"], at: now)
          @forwarded += 1
        rescue Refused => e
          @error = e.message
        end
      end

      # A question once forwarded, under its key or (should a duplicate
      # project name renumber its label) its root and <run>:<seq>.
      def forwarded?(root, key)
        local = key.split("@", 2).first
        @state.items.key?(key) || @state.items.any? { |k, v| v["root"] == root && k.split("@", 2).first == local }
      end

      # [root, key, question] for every live run's open question bound to the
      # owner key, in every project on the machine (pitch: asked entries only).
      def open_questions
        stores = Stores.machine(env: @env, clock: @clock)
        stores.roots.flat_map do |r|
          runs = Views.load_runs(r.store)
          workflows = runs.to_h { |run, _, s, _| [run, s.workflow] }
          Views.asked_of_owner(r.store, runs).select { |a| a.bound_key_id == @key.key_id }.map do |a|
            project = stores.label_of(r)
            key = "#{a.run}:#{a.seq}@#{project}"
            [r.store.root, key, { key: key, project: project, run: a.run, seq: a.seq, workflow: workflows[a.run],
                                  step: a.step, role: a.role, text: a.question, options: a.options,
                                  asked_at: a.asked_at }]
          end
        end
      end
    end
  end
end
