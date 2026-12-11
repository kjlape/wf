# frozen_string_literal: true

module Wf
  class Daemon
    # `wf daemon <name> ...` (D10): each subcommand is
    # Daemon::Commands::<Name> in lib/wf/daemon/commands/<name>.rb, so slices
    # add files, not branches here. Every subcommand reads the machine's runs
    # (Stores.machine), never the project wf is run in.
    class Command
      USAGE = <<~TEXT
        wf daemon run [--fresh-env]                 the daemon in the foreground (what systemd runs),
                                                    with the last one's agent variables as start
        wf daemon start [--fresh-env]               start the daemon (its user unit when installed),
                                                    with the last one's agent variables, or with
                                                    --fresh-env this shell's
        wf daemon status                            the daemon, and every live and paused run on the
                                                    machine (exit 3 when it is not running)
        wf daemon stop [--why <text>] [--timeout <dur>] [--now]
                                                    pause every live run at a step boundary, then stop
        wf daemon resume <run> | --all              resume paused runs in the daemon
        wf daemon restart [--why <text>] [--timeout <dur>] [--fresh-env]
                                                    stop, start on the installed wf, and resume what
                                                    the stop paused; the new daemon gets the last
                                                    one's agent variables, or with --fresh-env this
                                                    shell's
        wf daemon install [--fresh-env]             start the daemon at boot (a systemd user unit); it
                                                    gives agents this shell's agent variables, and the
                                                    last daemon's for any this shell lacks unless
                                                    --fresh-env
        wf daemon uninstall                         remove the unit
      TEXT

      # How start detaches `wf daemon run`: spawn(env, *argv, **options).
      SPAWN = ->(env, *argv, **options) { Process.detach(Process.spawn(env, *argv, **options)) }

      # What a subcommand gets. run: how Systemd calls systemctl. spawn: how
      # start detaches a daemon (SPAWN). wait: how long start waits for the
      # daemon to answer, in seconds.
      Context = Struct.new(:env, :cwd, :out, :err, :clock, :bin_dir, :run, :spawn, :wait, keyword_init: true) do
        def paths = Paths.new(env)
        def systemd = Systemd.new(env: env, run: run)
        def wf_argv = [File.join(bin_dir, "wf")]

        # The daemon's status answer, or nil when it is not running.
        def status
          return nil unless Daemon.lock_held?(paths.lock)

          answer = Client.request(env, { "op" => "status" }, timeout: 2)
          answer if answer["ok"]
        rescue Client::Down
          nil
        end

        # Starts the unit: true, or false after saying on err why not.
        def start_unit
          _, error, st = systemd.start
          return true if st.success?

          err.puts "wf: systemctl --user start #{Systemd::UNIT} failed: #{error.strip}"
          false
        end

        # Polls status for up to `wait` seconds: the answer, or nil after
        # saying on err where to look. A unit found inactive meanwhile is
        # started again, once: a stopping daemon frees its lock before its
        # process exits, and a systemctl start in between succeeds and does
        # nothing.
        def await_status
          stop = StopFlag.new(env).request
          unit = systemd # one, so where its file goes is asked once
          restarted = false
          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + wait
          until (answer = status)
            if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
              log = unit.installed? ? "journalctl --user -u #{Systemd::UNIT}" : paths.log
              err.puts "wf: the daemon did not answer within #{wait} s; see #{log}"
              return nil
            end
            if !restarted && down?(unit, stop)
              restarted = true
              return nil unless start_unit
            end
            sleep 0.1
          end
          answer
        end

        private

        # Whether the installed unit is inactive with nothing else to blame:
        # no daemon outside it has the lock, and no stop was asked for since
        # stop, the request (or nil) there was before.
        def down?(unit, stop)
          unit.installed? && unit.inactive? && !Daemon.lock_held?(paths.lock) &&
            !Stopping.waiting?(env) && StopFlag.new(env).request == stop
        end
      end

      def initialize(env:, cwd:, out:, err:, clock:, bin_dir:, run: Systemd::RUN, spawn: SPAWN, wait: 10)
        @ctx = Context.new(env: env, cwd: cwd, out: out, err: err, clock: clock, bin_dir: bin_dir, run: run,
                           spawn: spawn, wait: wait)
      end

      def call(args)
        name, *rest = args
        if name.nil? || %w[help -h --help].include?(name)
          @ctx.err.puts "usage:\n#{USAGE.gsub(/^/, "  ")}"
          return 64
        end

        file = File.join(__dir__, "commands", "#{name}.rb")
        unless name.match?(/\A[a-z][a-z-]*\z/) && File.file?(file)
          @ctx.err.puts "wf daemon #{name}: not built yet"
          return 64
        end

        require file
        Commands.const_get(name.split("-").map(&:capitalize).join).new(@ctx).call(rest)
      end
    end

    module Commands; end
  end
end
