# frozen_string_literal: true

module Wf
  module Hooks
    # `wf hooks`: each configured hook, its adapter and where the adapter
    # resolved. Reads only the user config; runs no adapter.
    class Command
      USAGE = <<~TEXT
        wf hooks                                    the inbox hooks in the user config, and where
                                                    each one's adapter is
      TEXT

      # bundled: where wf's own adapters are (tests pass a temp dir).
      def initialize(env:, out:, err:, bundled: BUNDLED)
        @env = env
        @out = out
        @err = err
        @bundled = bundled
      end

      def call(args)
        return list if args.empty?

        @err.puts "usage:\n#{USAGE.gsub(/^/, "  ")}"
        64
      end

      private

      def list
        config = Config.load(@env)
        if config.hooks.empty?
          @out.puts "wf: no hooks configured in #{Config.tilde(config.path, @env)}"
          @out.puts %(wf: to add one, see "Inbox hooks" in wf's README)
          return 0
        end

        rows = config.hooks.map do |h|
          path = Hooks.resolve(h.adapter, @env, bundled: @bundled)
          [h.name, h.adapter, path ? Config.tilde(path, @env) : "adapter not found on PATH"]
        end
        widths = rows.transpose.take(2).map { |col| col.map(&:length).max }
        rows.each { |name, adapter, where| @out.puts "#{name.ljust(widths[0])}  #{adapter.ljust(widths[1])}  #{where}" }
        0
      end
    end
  end
end
