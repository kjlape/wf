# frozen_string_literal: true

require_relative "resume"

module Wf
  class Daemon
    module Commands
      # `wf daemon start`: through the user unit when it is installed, else
      # `wf daemon run` detached; then waits for the daemon to answer. A
      # leftover stop request is cleared first, so runs start again, and the
      # runs still paused are counted: they wait for the owner (slice 10).
      # A daemon mid-stop is left alone, its request with it: the runs must
      # still see it for the stop to end. So is a wf daemon stop under way
      # with no daemon running, from before it writes its request until it
      # is done waiting on runs (Stopping.waiting?).
      # A daemon it starts records its agent variables (EnvRecord); each one
      # that differs from the last daemon's record is named on err. Under the
      # unit the daemon has the unit's, so that is said too, as is a
      # --fresh-env there, which changes nothing. A detached one gets the
      # last daemon's recorded values over this shell's (04b, owner), each
      # kept over another of the shell's named; --fresh-env gives it the
      # shell's.
      class Start
        USAGE = "usage: wf daemon start [--fresh-env]"
        UNIT_SETS = "wf: the daemon's unit sets its agent variables; " \
                    "wf daemon install --fresh-env sets them from this shell"
        UNIT_FRESH = "wf: --fresh-env changes nothing under the daemon's unit; " \
                     "wf daemon install --fresh-env gives it this shell's agent variables"

        # [env, lines]: what a detached daemon starts with, and what is said
        # as it does; lines is nil when there is no record to restore. The
        # caller's env when fresh or under the unit, which fixes the
        # daemon's environment: there --fresh-env changes nothing, which is
        # said (05).
        def self.launch(ctx, fresh:)
          return [ctx.env, fresh ? [UNIT_FRESH] : []] if ctx.systemd.installed?
          return [ctx.env, []] if fresh

          last = EnvRecord.new(ctx.paths).read or return [ctx.env, nil]
          EnvRecord.restore(ctx.env, last, EnvRecord.patterns(ctx.env))
        end

        # launch: restart's Start.launch, worked out before its stop.
        def initialize(ctx, launch: nil)
          @ctx = ctx
          @launch = launch
        end

        def call(args)
          unless args.empty? || args == ["--fresh-env"]
            @ctx.err.puts USAGE
            return 64
          end
          answer = @ctx.status
          return stopping("the daemon", answer["stopping"]) if answer && answer["stopping"]
          return stopping("wf", { "why" => StopFlag.new(@ctx.env).request&.fetch(:why) }) if Stopping.waiting?(@ctx.env)

          StopFlag.new(@ctx.env).clear!
          if answer
            @ctx.out.puts "wf: the daemon is already running (wf #{answer["version"]}, pid #{answer["pid"]})#{paused}"
            return 0
          end

          last = record.read
          unit = @ctx.systemd.installed?
          env, lines = @launch || Start.launch(@ctx, fresh: !args.empty?)
          (lines || []).each { |line| @ctx.err.puts line }
          if unit
            return 1 unless @ctx.start_unit
          else
            detach(env)
          end
          return 1 unless (answer = @ctx.await_status)

          changes(last, answer["pid"], unit)

          @ctx.out.puts "wf: the daemon is running (wf #{answer["version"]}, pid #{answer["pid"]})#{paused}"
          0
        end

        private

        # who: "the daemon" when the daemon answers that it is stopping, "wf"
        # when no daemon does but a wf daemon stop still waits on runs.
        def stopping(who, request)
          why = request["why"].to_s
          @ctx.err.puts "wf: #{who} is stopping#{" (#{why})" unless why.empty?}; " \
                        "wait for wf daemon stop to finish, or wf daemon stop --now"
          1
        end

        def paused
          n = Resume.paused(Stores.machine(env: @ctx.env, clock: @ctx.clock)).size
          return "" if n.zero?

          "; #{n} #{n == 1 ? "run is" : "runs are"} paused (wf daemon resume --all, or wf tui)"
        end

        def record = EnvRecord.new(@ctx.paths)

        # Names each agent variable the daemon (pid) recorded otherwise than
        # the last daemon. With no last record (the first daemon; one from
        # before Agent env) only a missing CLAUDE_CONFIG_DIR is said (05);
        # nothing when the new daemon recorded none.
        def changes(last, pid, unit)
          now = record.read
          return unless now && now["pid"] == pid

          lines = last ? EnvRecord.changes(last["env"], now["env"]) : EnvRecord.unrecorded(now["env"])
          lines << UNIT_SETS if unit && !lines.empty?
          lines.each { |line| @ctx.err.puts line }
        end

        # `wf daemon run` in its own process group, its output to daemon.log;
        # --fresh-env, as env is restored already (or fresh by choice).
        def detach(env)
          paths = @ctx.paths.prepare!
          File.open(paths.log, "a") do |log|
            @ctx.spawn.call(env, *@ctx.wf_argv, "daemon", "run", "--fresh-env", pgroup: true, chdir: paths.dir,
                                                                  in: File::NULL, out: log, err: log)
          end
        end
      end
    end
  end
end
