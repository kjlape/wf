# frozen_string_literal: true

require "json"
require "open3"
require "shellwords"
require_relative "../adapter"

module Wf
  module Adapters
    # Drives herdr through its CLI. Every response is parsed as JSON. Tabs and
    # panes are addressed only by the ids herdr returned; labels are never
    # matched.
    class Herdr < Adapter
      POLL = 0.5 # seconds between process-info polls while an agent restores
      SHELLS = %w[sh bash dash zsh fish ksh mksh tcsh csh nu login].freeze

      # Error codes that mean the server itself is going or gone, not that the
      # command failed: server_unavailable ("server is shutting down") and
      # server_not_running (no socket, or nothing listening on it).
      GONE = %w[server_unavailable server_not_running].freeze

      STATUS = { "working" => :busy, "blocked" => :busy, "idle" => :idle, "done" => :idle }.freeze

      def unseen_hint = "herdr: check `herdr integration status`"

      # Runs one herdr CLI call. Injectable for tests.
      class Shell
        def initialize(bin)
          @bin = bin
        end

        def call(*args)
          out, err, st = Open3.capture3(@bin, *args)
          [out, err, st.exitstatus]
        rescue Errno::ENOENT
          raise Adapter::Missing, "herdr: #{@bin} not found on PATH"
        end
      end

      attr_reader :workspace

      # socket: is tmux's; herdr has one server and ignores it.
      def initialize(env:, invocation_dir:, socket: nil, bin: env["HERDR_BIN_PATH"] || "herdr", shell: Shell.new(bin),
                     sleep: ->(s) { Kernel.sleep(s) }, now: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
        super()
        @env = env
        @sleep = sleep
        @now = now
        @invocation_dir = invocation_dir
        @shell = shell
        @seen_running = {}
        @adopted = {}
        @prompted = {}
        @group_roots = {}
      end

      def capabilities = %i[status group notify restore]

      # Refuses an incompatible server and finds the workspace to open tabs in.
      def bind!
        warnings = []
        st = herdr("status", "--json")
        server = st["server"] || {}
        raise Error, "herdr: no server is running (start herdr first)" unless server["running"]
        unless server["compatible"] && server["endpoint_compatible"] != false
          raise Error, "herdr: client #{st.dig("client", "version")} (protocol #{st.dig("client", "protocol")}) " \
                       "is not compatible with server #{server["version"]} (protocol #{server["protocol"]}); " \
                       "restart the herdr server"
        end
        if server["server_binary_stale"]
          warnings << "herdr server #{server["version"]} is older than the installed client " \
                      "#{st.dig("client", "version")}; it is compatible, but restart herdr when convenient"
        end
        @workspace = discover_workspace
        warnings
      end

      # :group — open the run's worktree as a herdr workspace linked to (and
      # shown under) the repo's workspace. herdr finds the source repo from
      # --cwd. Returns the new workspace id.
      def group(path:, repo:, label:)
        res = herdr("worktree", "open", "--cwd", repo, "--path", path, "--label", label, "--no-focus").fetch("result")
        ws = res.dig("workspace", "workspace_id") or raise Error, "herdr: worktree open returned no workspace id"
        # worktree open starts the workspace with a plain shell tab; it is
        # closed once the first role's tab exists.
        @group_roots[ws] = res.dig("tab", "tab_id") unless res["already_open"]
        ws
      end

      def launch(command:, env:, cwd:, label:, group: nil)
        args = ["tab", "create", "--workspace", group || @workspace, "--cwd", cwd, "--label", label, "--no-focus"]
        env.each { |k, v| args.push("--env", "#{k}=#{v}") unless k == "PATH" }
        res = herdr(*args).fetch("result")
        handle = Handle.new(res.dig("tab", "tab_id"), res.dig("root_pane", "pane_id"))
        raise Error, "herdr: tab create returned no tab or pane id" unless handle.window_id && handle.pane_id

        # herdr opens the tab in $HOME when --cwd is unusable, without an error.
        # Refuse to start the agent anywhere but where it was asked to run.
        actual = res.dig("root_pane", "cwd")
        if actual && !same_dir?(actual, cwd)
          close(handle)
          raise Error, "herdr: opened the tab in #{actual} instead of #{cwd}; the agent was not started"
        end

        # Shell rc files commonly rebuild PATH, so --env cannot carry it: set it
        # on the command line that starts the agent.
        line = env["PATH"] ? "export PATH=#{shell_quote(env["PATH"])}; #{command}" : command
        herdr("pane", "run", handle.pane_id, line)
        if (root = @group_roots.delete(group))
          begin
            herdr("tab", "close", root)
          rescue CommandError
            nil # cosmetic: an extra shell tab is left in the run's workspace
          end
        end
        handle
      end

      # Prefers herdr's paste-aware agent prompt. herdr refuses it for agents it
      # did not detect itself (agent_not_ready); fall back to literal text plus
      # Enter. A timeout here does not prove the prompt was not delivered: the
      # runner confirms delivery by the busy edge or the posted result.
      def send_text(handle, text)
        @prompted[handle.pane_id] = agent_info(handle)&.fetch("state_change_seq", nil) || 0
        begin
          herdr("agent", "prompt", handle.pane_id, text)
        rescue CommandError => e
          raise unless %w[agent_not_ready agent_not_found not_an_agent].include?(e.code)

          herdr("pane", "send-text", handle.pane_id, text)
          herdr("pane", "send-keys", handle.pane_id, "Enter")
        end
      end

      # herdr's agent lifecycle state. A turn that went working -> idle between
      # two polls would be invisible, so after a prompt, an idle state whose
      # state_change_seq has moved reports :busy once: the runner then sees the
      # busy and idle edges it would otherwise have missed.
      def status(handle)
        info = agent_info(handle)
        return :unknown unless info && info["agent"]

        st = STATUS.fetch(info["agent_status"], :unknown)
        since = @prompted[handle.pane_id]
        if since
          if st == :busy
            @prompted.delete(handle.pane_id)
          elsif st == :idle && info["state_change_seq"].to_i > since
            @prompted.delete(handle.pane_id)
            return :busy
          end
        end
        st
      end

      # A tab an earlier runner launched has had its start-up grace long ago:
      # its pane counts as alive only while something other than the shell
      # holds the foreground.
      def adopt(handle) = @adopted[handle.pane_id] = true

      # The launched command runs while something other than the pane's shell
      # holds the foreground. Before the command is first seen running (the
      # shell may still be starting) the pane counts as alive.
      def alive?(handle)
        info = process_info(handle) or return false
        running = agent_running?(info, nil)
        @seen_running[handle.pane_id] = true if running
        running || (!@seen_running[handle.pane_id] && !@adopted[handle.pane_id])
      end

      # The program a recorded launch command starts: the basename of its first
      # word that is not env, exec or NAME=value. nil when there is none, the
      # command is more than one shell command, or that word is a shell (the
      # pane's own login shell would match it) or a wrapper's flag
      # (`env -i ...`): the agent is then found as a launcher's.
      def self.agent_name(command)
        unquoted = command.to_s.gsub(/'[^']*'|"(?:\\.|[^"\\])*"/, "")
        return if unquoted.match?(/[;|]|&&/)

        words = Shellwords.split(command.to_s)
        word = words.find { |w| !%w[env exec].include?(w) && !w.match?(/\A[A-Za-z_][A-Za-z0-9_]*=/) }
        name = word && File.basename(word)
        name unless name.nil? || name.start_with?("-") || SHELLS.include?(name)
      rescue ArgumentError
        nil
      end

      # After a reboot herdr answers with its saved agent status before the
      # agent's process exists, and the pane shows its shell meanwhile. So a
      # resumed tab is back only once the launched agent holds the foreground;
      # agent_status is not read. The agent is the launched program by name, or,
      # for one started through a launcher (npx, uv run, a wrapper script), a
      # foreground group that is not the shell, holds a process that is not a
      # shell, and is the same group on two polls in a row. A tab herdr did not
      # restore is lost at once; a restored tab's pane is pane_not_found until
      # herdr respawns it (about 1.5 s after its server answers), so that is
      # waited out like the shell.
      def await_agent(handle, command:, grace:)
        return :lost unless window_exists?(handle)

        name = self.class.agent_name(command)
        deadline = @now.call + grace
        held = nil
        loop do
          info = process_info(handle)
          group = info && launched_group(info)
          if info && agent_running?(info, name) || (group && group == held)
            @seen_running[handle.pane_id] = true
            return :back
          end
          held = group
          return :lost if @now.call >= deadline

          @sleep.call(POLL)
        end
      end

      # herdr's server answers. Raises Adapter::Missing when herdr is not on
      # PATH, Adapter::Error when its answer can't be read.
      def server_up?
        herdr("status", "--json").dig("server", "running") == true
      rescue CommandError, Unavailable
        false
      end

      # The daemon's status line: "up", "unreachable" (not running, or an
      # answer wf can't read) or "not installed".
      def health
        server_up? ? "up" : "unreachable"
      rescue Missing
        "not installed"
      rescue Error
        "unreachable"
      end

      def close(handle)
        herdr("tab", "close", handle.window_id)
      rescue CommandError => e
        raise unless %w[tab_not_found pane_not_found].include?(e.code)
      end

      def notify(title:, body:)
        herdr("notification", "show", title, "--body", body, "--sound", "request")
      end

      def focus(handle)
        herdr("tab", "focus", handle.window_id)
        nil
      end

      # herdr calls a window a tab.
      def window_exists?(handle)
        herdr("tab", "get", handle.window_id)
        true
      rescue CommandError => e
        raise unless e.code == "tab_not_found"

        false
      end

      def agent_info(handle)
        herdr("agent", "get", handle.pane_id).dig("result", "agent")
      rescue CommandError => e
        raise unless %w[agent_not_found pane_not_found].include?(e.code)

        nil
      end

      class CommandError < Adapter::Error
        attr_reader :code

        def initialize(code, message)
          @code = code
          super(message)
        end
      end

      private

      # nil when herdr no longer has the pane.
      def process_info(handle)
        herdr("pane", "process-info", "--pane", handle.pane_id).dig("result", "process_info") || {}
      rescue CommandError => e
        raise unless e.code == "pane_not_found"

        nil
      end

      # With no single agent name, anything but the shell counts.
      def agent_running?(info, name)
        fg = info["foreground_process_group_id"]
        return !fg.nil? && fg != info["shell_pid"] unless name

        Array(info["foreground_processes"]).any? do |pr|
          pr["name"] == name || pr["name"] == name[0, 15] || File.basename(Array(pr["argv"]).first.to_s) == name
        end
      end

      # The foreground group, when it is not the shell's and holds something
      # other than a shell; nil otherwise.
      def launched_group(info)
        fg = info["foreground_process_group_id"]
        return if fg.nil? || fg == info["shell_pid"]
        return if Array(info["foreground_processes"]).all? { |pr| SHELLS.include?(pr["name"]) }

        fg
      end

      # Inside a herdr pane, use the caller's workspace. Outside, use the
      # workspace whose git repo root is the invocation directory's repo.
      def discover_workspace
        return @env["HERDR_WORKSPACE_ID"] if @env["HERDR_ENV"] == "1" && !@env["HERDR_WORKSPACE_ID"].to_s.empty?

        root = git_root(@invocation_dir)
        list = herdr("workspace", "list").dig("result", "workspaces") || []
        match = list.find { |w| root && w.dig("worktree", "repo_root") == root }
        return match["workspace_id"] if match

        raise Error, "herdr: wf run is not inside a herdr pane and no herdr workspace has repo root " \
                     "#{root || @invocation_dir}; run wf from a herdr pane or open the repo as a herdr workspace"
      end

      def git_root(dir)
        out, _err, st = Open3.capture3("git", "-C", dir, "rev-parse", "--show-toplevel")
        st.success? ? out.strip : nil
      rescue Errno::ENOENT
        nil
      end

      def herdr(*args)
        out, err, code = @shell.call(*args)
        # A herdr CLI cut by a signal: the machine is shutting down around it.
        raise Unavailable, "herdr went away (herdr #{args.first(2).join(" ")}: killed by a signal)" if code.nil?

        if code != 0
          parsed = begin
            JSON.parse(err)
          rescue JSON::ParserError
            nil
          end
          error = parsed.is_a?(Hash) ? parsed["error"] || {} : {}
          message = "herdr #{args.first(2).join(" ")}: #{error["message"] || err.strip}"
          raise Unavailable, "herdr went away (#{message})" if GONE.include?(error["code"])

          raise CommandError.new(error["code"] || "exit_#{code}", message)
        end
        out.strip.empty? ? {} : JSON.parse(out)
      rescue JSON::ParserError
        raise Error, "herdr #{args.first(2).join(" ")}: unparseable output: #{out.to_s[0, 200]}"
      end

      def same_dir?(a, b)
        File.realpath(a) == File.realpath(b)
      rescue SystemCallError
        a == b
      end

      def shell_quote(s) = "'#{s.gsub("'", %q('"'"'))}'"
    end
  end
end
