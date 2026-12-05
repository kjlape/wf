# frozen_string_literal: true

module Wf
  class Daemon
    module Commands
      # `wf daemon start`: through the user unit when it is installed, else
      # `wf daemon run` detached; then waits for the daemon to answer.
      class Start
        def initialize(ctx)
          @ctx = ctx
        end

        def call(args)
          unless args.empty?
            @ctx.err.puts "usage: wf daemon start"
            return 64
          end
          if (answer = status)
            @ctx.out.puts "wf: the daemon is already running (wf #{answer["version"]}, pid #{answer["pid"]})"
            return 0
          end

          systemd = @ctx.systemd
          if systemd.installed?
            _, err, st = systemd.start
            unless st.success?
              @ctx.err.puts "wf: systemctl --user start #{Systemd::UNIT} failed: #{err.strip}"
              return 1
            end
          else
            detach
          end
          wait
        end

        private

        def status
          return nil unless Daemon.lock_held?(@ctx.paths.lock)

          answer = Client.request(@ctx.env, { "op" => "status" }, timeout: 2)
          answer if answer["ok"]
        rescue Client::Down
          nil
        end

        # `wf daemon run` in its own process group, its output to daemon.log.
        def detach
          paths = @ctx.paths.prepare!
          File.open(paths.log, "a") do |log|
            pid = Process.spawn(@ctx.env, *@ctx.wf_argv, "daemon", "run", pgroup: true, chdir: paths.dir,
                                                                           in: File::NULL, out: log, err: log)
            Process.detach(pid)
          end
        end

        def wait
          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @ctx.wait
          until (answer = status)
            if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
              @ctx.err.puts "wf: the daemon did not answer within #{@ctx.wait} s; see #{log_hint}"
              return 1
            end
            sleep 0.1
          end
          @ctx.out.puts "wf: the daemon is running (wf #{answer["version"]}, pid #{answer["pid"]})"
          0
        end

        def log_hint
          @ctx.systemd.installed? ? "journalctl --user -u #{Systemd::UNIT}" : @ctx.paths.log
        end
      end
    end
  end
end
