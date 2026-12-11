# frozen_string_literal: true

require_relative "start"

module Wf
  class Daemon
    module Commands
      # `wf daemon run [--fresh-env]`: the daemon in the foreground, until
      # SIGTERM or SIGINT (exit 0). What systemd's ExecStart and a detached
      # start run. It restores the last daemon's agent variables as start
      # does (Start.launch, Agent env 05): not under the unit, whose
      # environment is the daemon's, nor with --fresh-env, which a detached
      # start passes as it has restored already.
      class Run
        def initialize(ctx)
          @ctx = ctx
        end

        def call(args)
          unless args.empty? || args == ["--fresh-env"]
            @ctx.err.puts "usage: wf daemon run [--fresh-env]"
            return 64
          end

          env, lines = args.empty? ? Start.launch(@ctx, fresh: false) : [@ctx.env, []]
          (lines || []).each { |line| @ctx.err.puts line }
          Daemon.new(env: env, clock: @ctx.clock, out: @ctx.err, wf_argv: @ctx.wf_argv).run
        end
      end
    end
  end
end
