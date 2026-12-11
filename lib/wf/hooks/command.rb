# frozen_string_literal: true

module Wf
  module Hooks
    # `wf hooks`: each configured hook, its adapter and where the adapter
    # resolved. Reads only the user config; runs no adapter.
    class Command
      USAGE = <<~TEXT
        wf hooks                                    the inbox hooks in the user config, and where
                                                    each one's adapter is
        wf hooks poll                               one pass of every hook: forward the owner's open
                                                    questions; exit 1 if any hook failed (a question
                                                    not forwarded is not a failure)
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

        rows = config.hooks.map do |h|
          path = Hooks.resolve(h.adapter, @env, bundled: @bundled)
          [h.name, h.adapter, path ? Config.tilde(path, @env) : "adapter not found on PATH"]
        end
        widths = rows.transpose.take(2).map { |col| col.map(&:length).max }
        rows.each { |name, adapter, where| @out.puts "#{name.ljust(widths[0])}  #{adapter.ljust(widths[1])}  #{where}" }
        0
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
          @out.puts "#{h.name.ljust(width)}  forwarded #{pass.forwarded}#{refused}"
          true
        rescue Failed => e
          @out.puts "#{h.name.ljust(width)}  failing: #{e.message}"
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
