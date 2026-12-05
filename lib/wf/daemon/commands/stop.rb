# frozen_string_literal: true

module Wf
  class Daemon
    module Commands
      # `wf daemon stop [--why <text>] [--timeout <dur>] [--now]`: pause every
      # live run on the machine at a step boundary, then stop the daemon
      # (Stopping). The timeout is --timeout, else [daemon] stop_timeout,
      # else none; --now kills at once.
      class Stop
        USAGE = "usage: wf daemon stop [--why <text>] [--timeout <dur>] [--now]"

        def initialize(ctx)
          @ctx = ctx
        end

        def call(args)
          opts = parse(args) or return usage
          timeout = opts[:now] ? 0 : timeout(opts[:timeout])
          stop = Stopping.begin(@ctx.env, why: opts[:why], clock: @ctx.clock)
          stop.wait(timeout: timeout, out: @ctx.out)
        rescue Config::Error => e
          @ctx.err.puts e.message
          opts && opts[:timeout] ? 64 : 1
        end

        private

        def parse(args)
          opts = {}
          args = args.dup
          until args.empty?
            case args.shift
            when "--why" then (opts[:why] = args.shift) or return nil
            when "--timeout" then (opts[:timeout] = args.shift) or return nil
            when "--now" then opts[:now] = true
            else return nil
            end
          end
          opts
        end

        def usage
          @ctx.err.puts USAGE
          64
        end

        def timeout(text)
          return Config.load(@ctx.env).daemon_stop_timeout unless text

          Config.duration(text)
        rescue Config::Error => e
          raise if text.nil?

          raise Config::Error, "wf: --timeout #{e.message}"
        end
      end
    end
  end
end
