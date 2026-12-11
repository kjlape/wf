# frozen_string_literal: true

module Wf
  module Hooks
    # `wf hooks`: each configured hook, its adapter, where the adapter
    # resolved and its health (slice 11), with the runs that wait for a workflow
    # to be trusted. Reads the user config, the hooks' state files and those
    # runs; runs no adapter.
    class Command
      USAGE = <<~TEXT
        wf hooks                                    the inbox hooks in the user config, where each
                                                    one's adapter is and its health; exit 1 if any
                                                    hook is failing
        wf hooks poll                               one pass of every hook: forward the owner's open
                                                    questions, and the steps waiting for them where
                                                    the hook sends steps, and the runs waiting for
                                                    their workflow to be trusted where it sends
                                                    trust; record the answers given there, trust and
                                                    start what was approved, and close the items of
                                                    those that ended;
                                                    exit 1 if any hook failed (one not forwarded is
                                                    not a failure)
      TEXT

      # bundled: where wf's own adapters are (tests pass a temp dir).
      def initialize(env:, out:, err:, clock: Clock.new, bundled: BUNDLED)
        @env = env
        @clock = clock
        @out = out
        @err = err
        @bundled = bundled
      end

      def call(args)
        return list if args.empty?
        return poll if args == ["poll"]

        @err.puts "usage:\n#{USAGE.gsub(/^/, "  ")}"
        64
      end

      private

      def list
        config = Config.load(@env)
        return none(config) if config.hooks.empty?

        now = @clock.now
        waiting = waiting_for_trust
        rows = config.hooks.map do |h|
          path = Hooks.resolve(h.adapter, @env, bundled: @bundled)
          [h.name, h.adapter, path ? Config.tilde(path, @env) : "adapter not found on PATH",
           Health.new(State.read(h.name, @env), now: now, waiting: h.sends.include?("trust") ? waiting : [])]
        end
        widths = rows.transpose.take(3).map { |col| col.map(&:length).max }
        rows.each do |*cols, health|
          @out.puts "#{cols.zip(widths).map { |c, w| c.ljust(w) }.join("  ")}  #{health.detail}"
          health.notes.each { |line| @out.puts "  #{line}" }
        end
        Waiting.new(@env, clock: @clock).damaged.each do |path|
          @out.puts "wf: #{Config.tilde(path, @env)} is damaged, so the runs it kept wait no more; delete it once you have looked"
        end
        rows.any? { |*, health| health.failing? } ? 1 : 0
      end

      # [request, run] for each run that starts once its workflow is trusted,
      # the one that waits longest first.
      def waiting_for_trust
        kept = Waiting.new(@env, clock: @clock)
        trust = Trust.from_env(@env)
        kept.requests.reject { |r| trust.trusted?(r["digest"]) }.flat_map { |r| kept.startable(r["digest"], [r]) }
            .sort_by { |_, run| run["at"] }
      end

      def none(config)
        @out.puts "wf: no hooks configured in #{Config.tilde(config.path, @env)}"
        @out.puts %(wf: to add one, see "Inbox hooks" in wf's README)
        0
      end

      # One pass per hook (P5), each hook's outcome on a line of its own.
      def poll
        key = OwnerKey.load(OwnerKey.dir(@env))
        unless key
          @err.puts "wf: there is no owner key in #{OwnerKey.dir(@env)}. Run: wf owner init"
          return 64
        end
        config = Config.load(@env)
        return none(config) if config.hooks.empty?

        width = config.hooks.map { |h| h.name.length }.max
        ok = config.hooks.map do |h|
          pass = Pass.new(h, env: @env, clock: @clock, key: key, bundled: @bundled).run
          refused = "; not forwarded: #{pass.not_forwarded.join(", ")}" if pass.not_forwarded.any?
          @out.puts "#{h.name.ljust(width)}  #{pass.did(always: "forwarded")}#{refused}"
          true
        rescue StandardError => e # one the pass did not foresee does not stop the next hook
          @out.puts "#{h.name.ljust(width)}  failing: #{Hooks.reason(e)}"
          false
        end
        ok.all? ? 0 : 1
      rescue OwnerKey::Error => e
        @err.puts e.message
        64
      end
    end
  end
end
