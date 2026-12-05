# frozen_string_literal: true

module Wf
  class Daemon
    module Commands
      # `wf daemon uninstall`: removes the user unit, unless the daemon holds
      # live runs (a registry entry whose run's lock is held). An entry kept
      # for recovery (a crashed run) does not stop it, but is said: without
      # the service only `wf daemon start` recovers it. Linger is left on.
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
          live, crashed = runs((@ctx.status || {}).fetch("held", []))
          if live.positive?
            @ctx.err.puts "wf: the daemon holds #{live} live run#{"s" unless live == 1}; wf daemon stop first"
            return 1
          end
          if crashed.positive?
            @ctx.err.puts "wf: #{crashed} crashed run#{crashed == 1 ? " waits" : "s wait"} for recovery; " \
                          "without the service, only wf daemon start recovers #{crashed == 1 ? "it" : "them"}"
          end

          systemd.uninstall!
          user = Systemd.user(@ctx.env)
          @ctx.out.puts "wf: removed; linger is left on (loginctl disable-linger #{user} turns it off)"
          0
        rescue Systemd::Failed => e
          @ctx.err.puts "wf: #{e.message}"
          1
        end

        private

        # [live, crashed]: how many held entries name a run whose lock is
        # held, and how many a running run nobody holds (recovery's).
        # Reserved entries (pid nil) and unreadable logs count as neither.
        def runs(held)
          held.each_with_object([0, 0]) do |h, counts|
            next if h["pid"].nil? || !h["root"].is_a?(String) || !h["run"].is_a?(String)

            store = Store.new(h["root"], clock: @ctx.clock)
            if store.live?(h["run"])
              counts[0] += 1
            elsif Signatures.project(store.events(h["run"])).running?
              counts[1] += 1
            end
          rescue Store::Error
            nil
          end
        end
      end
    end
  end
end
