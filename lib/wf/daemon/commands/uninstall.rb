# frozen_string_literal: true

module Wf
  class Daemon
    module Commands
      # `wf daemon uninstall`: removes the user unit, unless the daemon holds
      # live runs. Linger is left on.
      class Uninstall
        def initialize(ctx)
          @ctx = ctx
        end

        def call(args)
          unless args.empty?
            @ctx.err.puts "usage: wf daemon uninstall"
            return 64
          end
          systemd = @ctx.systemd
          unless systemd.installed?
            @ctx.out.puts "wf: #{Systemd::UNIT} is not installed; nothing to remove"
            return 0
          end
          held = (@ctx.status || {}).fetch("held", []).size
          if held.positive?
            @ctx.err.puts "wf: the daemon holds #{held} live runs; wf daemon stop first"
            return 1
          end

          systemd.uninstall!
          user = Systemd.user(@ctx.env)
          @ctx.out.puts "wf: removed; linger is left on (loginctl disable-linger #{user} turns it off)"
          0
        rescue Systemd::Failed => e
          @ctx.err.puts "wf: #{e.message}"
          1
        end
      end
    end
  end
end
