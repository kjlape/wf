# frozen_string_literal: true

module Wf
  class Daemon
    module Commands
      # `wf daemon install`: the systemd user unit with linger (D9), so the
      # daemon starts at boot with no login and restarts after a crash. The
      # unit gives agents the config's whitelisted variables: the last
      # daemon's record (EnvRecord) over this shell's, by start's rule
      # (EnvRecord.restore, 05), each kept over another of the shell's
      # named on err as start names it; --fresh-env takes this shell's
      # alone. Where each came from is named on out, and a name the unit
      # leaves unset on err, never a value.
      class Install
        USAGE = "usage: wf daemon install [--fresh-env]"
        DETACHED = "wf: the daemon was started without systemd; wf daemon restart moves it under systemd"
        NO_SYSTEMD = "wf daemon install needs systemd's user manager (systemctl --user); wf works without the daemon"

        def initialize(ctx)
          @ctx = ctx
        end

        def call(args)
          fresh = args == ["--fresh-env"]
          unless args.empty? || fresh
            @ctx.err.puts USAGE
            return 64
          end
          unless systemctl_on_path?
            @ctx.err.puts NO_SYSTEMD
            return 1
          end
          if @ctx.env["WF_BIN_DIR"].to_s.empty?
            @ctx.err.puts "wf: installed from a checkout (#{@ctx.bin_dir}); bin/install puts wf on PATH first"
          end

          patterns = Config.load(@ctx.env).agent_env
          shell = AgentEnv.select(@ctx.env, patterns)
          last = EnvRecord.new(@ctx.paths).read unless fresh
          env, kept = last ? EnvRecord.restore(@ctx.env, last, patterns) : [@ctx.env, []]
          agents = AgentEnv.select(env, patterns)
          recorded = agents.reject { |name, _| shell.key?(name) }
          systemd = @ctx.systemd
          running = !@ctx.status.nil?
          # A daemon running with no unit was started without systemd: starting
          # the service now would make a second one that fails on the lock.
          detached = running && !systemd.installed?
          changed = systemd.install!(bin_dir: @ctx.bin_dir, path: @ctx.env["PATH"].to_s,
                                     user: Systemd.user(@ctx.env), start: !detached, agents: agents)
          @ctx.out.puts "wf: the unit changed; wf daemon restart picks it up" if changed && running
          kept.each { |line| @ctx.err.puts line }
          say_sources(shell.select { |name, value| agents[name] == value }, recorded, unset(patterns, agents))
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

        # The whitelist's plain names (not globs, nor ones never picked) the
        # unit leaves unset.
        def unset(patterns, agents)
          patterns.reject { |p| p.include?("*") || agents.key?(p) || AgentEnv.select({ p => "" }, [p]).empty? }.sort
        end

        def say_sources(shell, recorded, unset)
          unless shell.empty?
            @ctx.out.puts "wf: the unit gives agents #{shell.keys.join(", ")} from this shell; " \
                          "wf daemon install again updates them"
          end
          unless recorded.empty?
            @ctx.out.puts "wf: the unit gives agents #{recorded.keys.join(", ")} from the last daemon's record, " \
                          "as this shell has none; wf daemon install --fresh-env leaves them out"
          end
          return if unset.empty?

          claude = "; agents will use ~/.claude" if unset.include?(EnvRecord::CLAUDE)
          @ctx.err.puts "wf: the unit leaves #{unset.join(", ")} unset#{claude}"
        end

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
