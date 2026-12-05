# frozen_string_literal: true

module Wf
  class Daemon
    # `wf daemon <name> ...` (D10): each subcommand is
    # Daemon::Commands::<Name> in lib/wf/daemon/commands/<name>.rb, so slices
    # add files, not branches here. Every subcommand reads the machine's runs
    # (Stores.machine), never the project wf is run in.
    class Command
      USAGE = <<~TEXT
        wf daemon run                               the daemon in the foreground (what systemd runs)
        wf daemon start                             start the daemon (its user unit when installed)
        wf daemon status                            the daemon, and every live and paused run on the
                                                    machine (exit 3 when it is not running)
        wf daemon stop [--why <text>] [--timeout <dur>] [--now]
                                                    pause every live run at a step boundary, then stop
        wf daemon resume <run> | --all              resume paused runs in the daemon
        wf daemon restart [--why <text>] [--timeout <dur>]
                                                    stop, start on the installed wf, and resume what
                                                    the stop paused
        wf daemon install | uninstall               start the daemon at boot (a systemd user unit)
      TEXT

      # What a subcommand gets. run: how Systemd calls systemctl. wait: how
      # long start waits for the daemon to answer, in seconds.
      Context = Struct.new(:env, :cwd, :out, :err, :clock, :bin_dir, :run, :wait, keyword_init: true) do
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

        # Polls status for up to `wait` seconds: the answer, or nil after
        # saying on err where to look.
        def await_status
          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + wait
          until (answer = status)
            if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
              log = systemd.installed? ? "journalctl --user -u #{Systemd::UNIT}" : paths.log
              err.puts "wf: the daemon did not answer within #{wait} s; see #{log}"
              return nil
            end
            sleep 0.1
          end
          answer
        end
      end

      def initialize(env:, cwd:, out:, err:, clock:, bin_dir:, run: Systemd::RUN, wait: 10)
        @ctx = Context.new(env: env, cwd: cwd, out: out, err: err, clock: clock, bin_dir: bin_dir, run: run, wait: wait)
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
