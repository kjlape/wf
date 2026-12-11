# frozen_string_literal: true

module Wf
  class Daemon
    module Commands
      # `wf daemon install`: the systemd user unit with linger (D9), so the
      # daemon starts at boot with no login and restarts after a crash. The
      # unit gives agents the config's whitelisted variables from this shell,
      # named (never their values) on out.
      class Install
        DETACHED = "wf: the daemon was started without systemd; wf daemon restart moves it under systemd"
        NO_SYSTEMD = "wf daemon install needs systemd's user manager (systemctl --user); wf works without the daemon"

        def initialize(ctx)
          @ctx = ctx
        end

        def call(args)
          unless args.empty?
            @ctx.err.puts "usage: wf daemon install"
            return 64
          end
          unless systemctl_on_path?
            @ctx.err.puts NO_SYSTEMD
            return 1
          end
          if @ctx.env["WF_BIN_DIR"].to_s.empty?
            @ctx.err.puts "wf: installed from a checkout (#{@ctx.bin_dir}); bin/install puts wf on PATH first"
          end

          agents = AgentEnv.select(@ctx.env, Config.load(@ctx.env).agent_env)
          systemd = @ctx.systemd
          running = !@ctx.status.nil?
          # A daemon running with no unit was started without systemd: starting
          # the service now would make a second one that fails on the lock.
          detached = running && !systemd.installed?
          changed = systemd.install!(bin_dir: @ctx.bin_dir, path: @ctx.env["PATH"].to_s,
                                     user: Systemd.user(@ctx.env), start: !detached, agents: agents)
          @ctx.out.puts "wf: the unit changed; wf daemon restart picks it up" if changed && running
          unless agents.empty?
            @ctx.out.puts "wf: the unit gives agents #{agents.keys.join(", ")} from this shell; " \
                          "wf daemon install again updates them"
          end
          @ctx.out.puts DETACHED if detached
          return 1 unless (answer = @ctx.await_status)

          @ctx.out.puts "wf: the daemon starts at boot and is running " \
                        "(wf #{answer["version"]}, pid #{answer["pid"]})"
          0
        rescue Systemd::Failed => e
          @ctx.err.puts "wf: #{e.message}"
          1
        rescue Config::Error => e
          @ctx.err.puts e.message
          1
        end

        private

        def systemctl_on_path?
          @ctx.env["PATH"].to_s.split(File::PATH_SEPARATOR).any? do |dir|
            file = File.join(dir, "systemctl")
            File.file?(file) && File.executable?(file)
          end
        end
      end
    end
  end
end
