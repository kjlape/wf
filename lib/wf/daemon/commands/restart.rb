# frozen_string_literal: true

require "stringio"
require_relative "resume"
require_relative "start"

module Wf
  class Daemon
    module Commands
      # `wf daemon restart [--why <text>] [--timeout <dur>]`: how the daemon
      # moves onto the wf `wf self-update` installed (pitch section 6). A
      # graceful stop (09), a start (10: the unit's ExecStart, or this wf's
      # bin dir, is the new shim), then the runs that stop paused are resumed
      # in the new daemon, except one the new wf can't carry on: it stays
      # paused, with run.not_resumed{cause: "restart"} saying why (D4). A
      # stop that had to kill still starts (the daemon recovers the runs it
      # held) but exits 1; ctrl-c, a refused stop or a daemon still up start
      # nothing. The new daemon gets the agent variables the last one
      # recorded (EnvRecord) over this shell's environment; --fresh-env
      # gives it this shell's, as does a missing record, which is said.
      # Under the unit the daemon gets the unit's environment whatever
      # restart has, and Start says what changed.
      class Restart
        USAGE = "usage: wf daemon restart [--why <text>] [--timeout <dur>] [--fresh-env]"
        NO_RECORD = "wf: no record of the last daemon's agent variables; the new daemon gets this shell's"

        def initialize(ctx)
          @ctx = ctx
        end

        def call(args)
          opts = parse(args) or return usage
          timeout = timeout(opts[:timeout])
          env = daemon_env(opts[:fresh_env])
          stop = Stopping.begin(@ctx.env, why: opts.fetch(:why, "restart"), clock: @ctx.clock)
          stopped = stop.wait(timeout: timeout, out: @ctx.out)
          return 1 unless stopped.zero? || stop.startable?

          answer = start(env) or return 1
          build = Version.build_for(@ctx.env, answer["pid"])
          unless Version.same?(answer["version"], build)
            @ctx.err.puts "wf: the daemon came back on wf #{Version.label(answer["version"], build)}, " \
                          "not #{Version.label(VERSION, Wf.build)}"
            return 1
          end
          resumed = resume(stop.request[:id])
          stopped.zero? ? resumed : 1
        rescue Config::Error => e
          @ctx.err.puts e.message
          opts[:timeout] ? 64 : 1
        end

        private

        def parse(args)
          opts = {}
          args = args.dup
          until args.empty?
            case args.shift
            when "--why" then (opts[:why] = args.shift) or return nil
            when "--timeout" then (opts[:timeout] = args.shift) or return nil
            when "--fresh-env" then opts[:fresh_env] = true
            else return nil
            end
          end
          opts
        end

        # --timeout, else [daemon] stop_timeout, else none: as wf daemon stop.
        def timeout(text)
          return Config.load(@ctx.env).daemon_stop_timeout unless text

          Config.duration(text)
        rescue Config::Error => e
          raise if text.nil?

          raise Config::Error, "wf: --timeout #{e.message}"
        end

        def usage
          @ctx.err.puts USAGE
          64
        end

        # What a detached daemon starts with: this shell's environment, with
        # the last daemon's recorded agent variables over it unless fresh.
        # Read before the stop, though the record outlives the daemon.
        def daemon_env(fresh)
          return @ctx.env if fresh || @ctx.systemd.installed?

          last = EnvRecord.new(@ctx.paths).read
          return @ctx.env.merge(last["env"]) if last

          @ctx.err.puts NO_RECORD
          @ctx.env
        end

        # 10's start, its own line left out (restart says where the daemon
        # is once it has resumed); the daemon's status answer, or nil.
        def start(env)
          quiet = @ctx.dup.tap { |c| c.out = StringIO.new }
          return nil unless Start.new(quiet, env: env).call([]).zero?

          @ctx.status
        end

        # The runs whose pause is this stop's, oldest first, each through
        # 10's resume unless the new wf can't carry it on.
        def resume(id)
          Resume.ready!(@ctx.env)
          stores = Stores.machine(env: @ctx.env, clock: @ctx.clock)
          resumed = []
          left = Resume.paused(stores) { |p| p[:stop] == id }.map(&:first).select do |qrun|
            if (reason = blocker(stores, qrun))
              stay(stores, qrun, reason)
            else
              resumed << Resume.resume(stores, qrun, env: @ctx.env)
              false
            end
          rescue Resume::Refused => e
            @ctx.err.puts "wf: #{qrun} not resumed: #{e.message.delete_prefix("wf: ")}"
            true
          end
          list = " (#{resumed.join(", ")})" unless resumed.empty?
          @ctx.out.puts "wf: the daemon is on wf #{Version.label(VERSION, Wf.build)}; resumed #{resumed.size} " \
                        "#{resumed.size == 1 ? "run" : "runs"}#{list}"
          left.empty? ? 0 : 1
        rescue Resume::Refused => e
          @ctx.err.puts e.message
          1
        end

        # Why this wf can't carry the run on, or nil: its bound source fails
        # to load (pinned to a newer wf, a DSL error), or its wf_version pin
        # is behind migration steps. Any other refusal is left to the resume,
        # which says it.
        def blocker(stores, qrun)
          t = Wf::Resume.target(stores, qrun)
          project = Project.resolve(cwd: t.dir, env: @ctx.env.merge("WF_STATE_DIR" => t.store.root)).info
          definition, = Wf::Resume.bound(t.store, t.store.events(t.run), Trust.from_env(@ctx.env), project)
          pin = definition.wf_version
          return nil unless pin && Migrate.behind?(pin)

          "workflow.rb is pinned to wf #{pin}; wf migrate prints the steps to #{VERSION}"
        rescue DSL::Error => e
          e.message.delete_prefix("wf: ")
        rescue *Resume::ERRORS
          nil
        end

        # Records why the run stays paused, under its lock (D4), and says so.
        def stay(stores, qrun, reason)
          store, run = stores.route(qrun)
          store.hold_run(run) do
            store.append(run, type: "run.not_resumed", author: "runner",
                              payload: { "by" => "daemon", "cause" => "restart", "reason" => reason })
          end
          @ctx.err.puts "wf: #{qrun} stays paused: #{reason}"
          true
        rescue Store::Error => e
          @ctx.err.puts "wf: #{qrun} stays paused: #{reason} (not recorded: #{e.message.delete_prefix("wf: ")})"
          true
        end
      end
    end
  end
end
