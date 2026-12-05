# frozen_string_literal: true

module Wf
  class Daemon
    module Commands
      # `wf daemon run`: the daemon in the foreground, until SIGTERM or
      # SIGINT (exit 0). What systemd's ExecStart and a detached start run.
      class Run
        def initialize(ctx)
          @ctx = ctx
        end

        def call(args)
          unless args.empty?
            @ctx.err.puts "usage: wf daemon run"
            return 64
          end

          Daemon.new(env: @ctx.env, clock: @ctx.clock, out: @ctx.err, wf_argv: @ctx.wf_argv).run
        end
      end
    end
  end
end
