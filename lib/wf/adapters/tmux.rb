# frozen_string_literal: true

require "shellwords"
require_relative "../adapter"
require_relative "../subprocess"

module Wf
  module Adapters
    # Drives tmux through its CLI (SPIKES.md, "tmux spike"). Each run gets its
    # own session; each agent a window in it, tagged @wf_run. Sessions,
    # windows and panes are addressed only by the ids tmux printed ($n, @n,
    # %n); names are labels for people. tmux reports no agent status: liveness
    # is whether something other than the pane's shell holds its foreground.
    class Tmux < Adapter
      FORMAT = '#{session_id} #{window_id} #{pane_id} #{pane_current_path}' # rubocop:disable Lint/InterpolationCheck
      # tmux prints a tab in -F's output as _, so fields are split on |; the
      # tag is a run id and the pid a number.
      PANE = '#{@wf_run}|#{pane_pid}|#{pane_current_command}' # rubocop:disable Lint/InterpolationCheck
      # A session's windows: the run each is tagged for, and the run whose
      # session opened with it.
      WINDOW = '#{session_name}|#{@wf_run}|#{@wf_first}|#{window_id}|#{pane_id}' # rubocop:disable Lint/InterpolationCheck
      # The initial window's tag and mark, read before it is killed.
      FIRST = '#{@wf_run}|#{@wf_first}' # rubocop:disable Lint/InterpolationCheck
      START_WAIT = 60 # seconds send_text waits for the agent to take the foreground
      SETTLE = 1.0 # seconds between the agent taking the foreground and its first prompt
      POLL = 0.2
      PATH_WAIT = 5 # seconds a new pane with no path yet is asked for it again
      PANE_PATH = '#{pane_id}|#{pane_current_path}' # rubocop:disable Lint/InterpolationCheck
      # The target, or its server, is not there: the window is gone.
      GONE = /can't find|no server running|error connecting/

      # Runs one tmux CLI call, without the caller's TMUX and TMUX_PANE, so a
      # plain `tmux` never drifts to the server the caller sits in (D18),
      # unless env: gives them (the TUI's host, and its switch-client), and
      # without what the daemon tells its children: a server the call starts
      # keeps its environment for every window, the owner's too. That is its
      # mark and run id, and in the daemon's child (daemon_child:) also
      # WF_STATE_DIR, the run's project's; a terminal's is the owner's own.
      # Injectable for tests.
      class Shell
        UNSET = { "TMUX" => nil, "TMUX_PANE" => nil }.freeze

        def initialize(bin, daemon_child: false)
          @bin = bin
          @unset = { Daemon::CHILD_MARK => nil, "WF_DAEMON_RUN" => nil }
          @unset["WF_STATE_DIR"] = nil if daemon_child
        end

        def call(*args, stdin: nil, env: UNSET)
          env = @unset.merge(env)
          out, err, st = Subprocess.capture3(env, @bin, *args, stdin_data: stdin.to_s)
          [out, err, st.exitstatus]
        rescue Errno::ENOENT
          raise Adapter::Missing, "tmux: #{@bin} not found on PATH"
        end
      end

      class CommandError < Adapter::Error
        attr_reader :status, :stderr

        def initialize(status, stderr, message)
          @status = status
          @stderr = stderr
          super(message)
        end
      end

      # The tty's foreground process group, from the pane's shell pid; nil
      # when the process is gone.
      TPGID = lambda do |pid|
        out, = Subprocess.capture3("ps", "-o", "tpgid=", "-p", pid.to_s)
        out.strip.empty? ? nil : out.to_i
      end

      # host: the TUI's own tmux (Muxes.host): every call keeps the env's TMUX
      # and TMUX_PANE, so it reaches $TMUX's server; socket: is ignored.
      def initialize(env:, invocation_dir:, socket: nil, bin: "tmux",
                     shell: Shell.new(bin, daemon_child: Daemon.child?(env)), tpgid: TPGID,
                     sleep: ->(s) { Kernel.sleep(s) }, now: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) },
                     host: false)
        super()
        @env = env
        @invocation_dir = invocation_dir
        @host = host
        @socket = socket unless host
        @shell = shell
        @tpgid = tpgid
        @sleep = sleep
        @now = now
        @firsts = {} # session id => the initial window's [window_id, mark], until the first launch kills it
        @seen_running = {}
        @adopted = {}
        @sessions = {} # a recorded session id => the session launches use, once checked or opened
        @settled = {}
        @sends = 0
      end

      def capabilities = %i[group notify]

      def name = "tmux"

      def window_word = "window"

      # Every run gets its own session, worktree or not (D20).
      def group_each_run? = true

      # Starts no server: new-session does that on demand.
      def bind!
        tmux("-V")
        []
      end

      def health
        "installed (#{tmux("-V").strip.delete_prefix("tmux ")})"
      rescue Missing
        "not installed"
      end

      # The run's session, wf-<project>-<run>; returns its id. Its initial
      # window holds the session open until the first launch has a window of
      # its own, then is killed (D21, Agent env 04a); it is marked in case
      # another runner makes that launch: a run can be detached before its
      # first agent.
      def group(path:, repo:, label:) # rubocop:disable Lint/UnusedMethodArgument
        session = session_name(label)
        begin
          out = tmux("new-session", "-d", "-s", session, "-c", path, "-x", "200", "-y", "50", "-P", "-F", FORMAT)
        rescue CommandError => e
          raise unless e.stderr.start_with?("duplicate session")

          raise Error, "tmux: a tmux session named #{session} already exists; the run was not started"
        end
        id, window, pane, actual = out.chomp.split(" ", 4)
        check_path("session", actual, path, pane) { kill("kill-session", "-t", id) }
        tmux("set-option", "-w", "-t", window, "@wf_first", label)
        @firsts[id] = [window, label]
        @sessions[id] = id
      end

      # Every agent gets a new window, its env given with -e, so no value is
      # ever typed into a shell's history or scrollback (Agent env 04a). The
      # agent is typed into the window's shell, never given as the window's
      # command, so the shell stays when it exits (D22). The TUI's host,
      # given no group, opens its command (`wf run`, `wf resume`) in a
      # window of the TUI's own session, untagged (cycle multiplexers 09).
      def launch(command:, env:, cwd:, label:, group: nil)
        return open_window(tui_session(label), label, cwd, env, command, tag: nil) if @host && !group
        raise Error, "tmux: no session to open #{label} in (the run has no group)" unless group

        group = session_for(group, env["WF_RUN"], cwd)
        handle = open_window(group, label, cwd, env, command, tag: env["WF_RUN"])
        kill_first(group)
        handle
      end

      # Pastes the text as one bracketed paste, then Enter, once the agent
      # holds the pane's foreground (D27). A uniquely named buffer, deleted
      # even when the paste fails: buffers are server-global.
      def send_text(handle, text)
        await_foreground(handle)
        buffer = "wf-#{Process.pid}-#{handle.pane_id.delete("%")}-#{@sends += 1}"
        tmux("load-buffer", "-b", buffer, "-", stdin: text.sub(/\n+\z/, ""))
        tmux("paste-buffer", "-p", "-d", "-b", buffer, "-t", handle.pane_id)
        tmux("send-keys", "-t", handle.pane_id, "Enter")
      ensure
        begin
          tmux("delete-buffer", "-b", buffer) if buffer
        rescue CommandError
          nil # -d already deleted it
        end
      end

      # Something other than the pane's shell holds the foreground. Before the
      # agent is first seen running (the shell may still be starting) the pane
      # counts as alive.
      def alive?(handle)
        running = agent_running?(handle)
        return false if running.nil?

        @seen_running[handle.pane_id] = true if running
        running || (!@seen_running[handle.pane_id] && !@adopted[handle.pane_id])
      end

      # Resume (slice 07). A window an earlier runner launched has had its
      # start-up grace long ago: it is alive only while something other than
      # the shell holds its foreground.
      def adopt(handle) = @adopted[handle.pane_id] = true

      # tmux restores nothing (no :restore), so a window that is gone, on a
      # server that is down, or tagged for another run (ids restart with the
      # server) is lost at once. Otherwise the agent is back when the launched
      # program holds the foreground by name, or when one group other than the
      # shell's holds it on two polls in a row; lost after grace.
      def await_agent(handle, command:, grace:)
        return :lost unless window_exists?(handle)

        name = self.class.agent_name(command)
        deadline = @now.call + grace
        held = nil
        loop do
          _, pid, current = pane_info(handle.pane_id, handle.run)
          return :lost unless pid

          fg = @tpgid.call(pid)
          group = fg unless fg.nil? || fg == pid.to_i
          if group && (group == held || (name && [name, name[0, 15]].include?(current)))
            @seen_running[handle.pane_id] = true
            return :back
          end
          held = group
          return :lost if @now.call >= deadline

          @sleep.call(POLL)
        end
      end

      # Kills the handle's window, unless it carries another run's tag (ids
      # are reused after a server restart, D25).
      def close(handle)
        kill("kill-window", "-t", handle.window_id) if window_exists?(handle)
      end

      def window_exists?(handle) = !pane_info(handle.window_id, handle.run).nil?

      # --- The TUI inside tmux (cycle multiplexers 08) ---

      NOTIFY_MS = 5000 # how long display-message shows a notification

      def host? = @host

      # A one-line message on every client attached to the server; none
      # attached, nothing shown and nothing said (D26). The text is a format,
      # so # is doubled.
      def notify(title:, body:)
        text = "#{title}: #{body}".gsub(/\s*\n\s*/, " ").gsub("#", "##")
        tmux("list-clients", "-F", "\#{client_tty}").lines.map(&:chomp).reject(&:empty?).each do |tty|
          tmux("display-message", "-c", tty, "-d", NOTIFY_MS.to_s, text)
        end
        nil
      end

      # nil once the TUI's client shows the handle's window: switch-client,
      # when the TUI sits in tmux on the run's server (a window id selects its
      # session too). Otherwise the command that attaches to it, which
      # selects the window as well (probed on tmux 3.7b).
      def focus(handle)
        if inside_tmux? && same_server?
          tmux("switch-client", "-t", handle.window_id, inside: true)
          return nil
        end

        ["tmux", *(["-L", Shellwords.escape(@socket)] if @socket), "attach", "-t", handle.window_id].join(" ")
      end

      private

      # A new window in session, its command typed into the shell. -e PATH is
      # ignored (the client's PATH wins), and rc files rebuild it: it is
      # exported on the typed line instead. tag: the run the window is
      # tagged for (D25), or nil.
      def open_window(session, label, cwd, env, command, tag:)
        vars = env.except("PATH").flat_map { |k, v| ["-e", "#{k}=#{v}"] }
        out = tmux("new-window", "-d", "-t", "#{session}:", "-n", label, "-c", cwd, *vars, "-P", "-F", FORMAT)
        _, window, pane, actual = out.chomp.split(" ", 4)
        # A missing -c opens the window in $HOME, with exit 0.
        check_path("window", actual, cwd, pane) { kill("kill-window", "-t", window) }
        handle = Handle.new(window, pane, tag)
        tag(handle)
        type(handle, env["PATH"] ? "export PATH=#{quote(env["PATH"])}; #{command}" : command)
        handle
      end

      # Refuses a new session or window that opened anywhere but in dir. The
      # block closes it, also when the check itself is cut short (Ctrl-C).
      def check_path(thing, actual, dir, pane)
        actual = await_path(pane) if actual.to_s.empty?
        opened = same_dir?(actual, dir)
        return if opened

        raise Error, "tmux: opened the #{thing} in #{actual} instead of #{dir}; the agent was not started"
      ensure
        yield unless opened
      end

      # A new pane's path, or "" once its wait is over or the pane is gone.
      # tmux reads it from the terminal's foreground process, and prints none
      # when it answers before the forked shell has taken the terminal, as on
      # a busy machine.
      def await_path(pane)
        deadline = @now.call + PATH_WAIT
        loop do
          lines = tmux("list-panes", "-t", pane, "-F", PANE_PATH).lines.map { |l| l.chomp.split("|", 2) }
          path = lines.assoc(pane)&.last.to_s
          return path if !path.empty? || @now.call >= deadline

          @sleep.call(POLL)
        end
      rescue CommandError => e
        raise unless e.stderr.match?(GONE)

        ""
      end

      # What is gone already needs no closing.
      def kill(*args)
        tmux(*args)
      rescue CommandError => e
        raise unless e.stderr.match?(GONE)
      end

      # Kills the session's initial window once a launch has opened another,
      # so the session never ends; only while it is still the run's
      # untouched one (untagged, its mark ours), as ids restart with the
      # server (D25). Gone, it needs no killing.
      def kill_first(session)
        window, mark = @firsts.delete(session)
        return unless window

        tag, first = tmux("list-panes", "-t", window, "-F", FIRST).lines.first.to_s.chomp.split("|", 2)
        kill("kill-window", "-t", window) if tag.to_s.empty? && first == mark
      rescue CommandError => e
        raise unless e.stderr.match?(GONE)
      end

      def tag(handle)
        tmux("set-option", "-w", "-t", handle.window_id, "@wf_run", handle.run) if handle.run
      end

      # Sent at once: the pty buffers it until the shell's prompt.
      def type(handle, line)
        tmux("send-keys", "-t", handle.pane_id, "-l", line)
        tmux("send-keys", "-t", handle.pane_id, "Enter")
      end

      # The id of the session the TUI's own pane is in. The pane exists, so
      # display-message (which never checks its target) is safe here.
      def tui_session(label)
        pane = @env["TMUX_PANE"].to_s
        raise Error, "tmux: TMUX_PANE is not set, so there is no session to open #{label} in" if pane.empty?

        tmux("display-message", "-p", "-t", pane, "\#{session_id}").chomp
      end

      # true or false; nil when the pane is gone or not the handle's run's.
      def agent_running?(handle)
        _, pid, = pane_info(handle.pane_id, handle.run)
        return unless pid

        fg = @tpgid.call(pid)
        !fg.nil? && fg != pid.to_i
      end

      # [tag, pane_pid, command] of the target's first pane; nil when it is
      # gone or tagged for another run.
      def pane_info(target, run)
        tag, pid, command = tmux("list-panes", "-t", target, "-F", PANE).lines.first.to_s.chomp.split("|", 3)
        return if run && tag != run

        [tag, pid, command]
      rescue CommandError => e
        raise unless e.stderr.match?(GONE)

        nil
      end

      def await_foreground(handle)
        deadline = @now.call + START_WAIT
        loop do
          case agent_running?(handle)
          when nil then raise Error, "tmux: pane #{handle.pane_id} is gone; the prompt was not sent"
          when true
            @sleep.call(SETTLE) unless @settled[handle.pane_id]
            @settled[handle.pane_id] = @seen_running[handle.pane_id] = true
            return
          end
          if @now.call >= deadline
            raise Error, "tmux: the agent in pane #{handle.pane_id} did not start within #{START_WAIT}s; " \
                         "the prompt was not sent"
          end

          @sleep.call(POLL)
        end
      end

      # Resume (slice 07). The session a launch lands in: the recorded one
      # while it is still this run's (its name, as ids restart with the
      # server), or else a new one under the same name, which later launches
      # in this process use too.
      def session_for(recorded, run, cwd)
        return recorded unless recorded && run
        return @sessions[recorded] if @sessions.key?(recorded)

        @sessions[recorded] = our_session?(recorded, run) ? recorded : group(path: cwd, repo: nil, label: run)
      end

      # Named for the run; whatever the project part, which is $WF_PROJECT
      # only in some runners' environment. Finds its initial window too, if
      # no agent has been launched there yet, for the next launch to kill.
      def our_session?(id, run)
        windows = tmux("list-windows", "-t", id, "-F", WINDOW).lines.map { |l| l.chomp.split("|", 5) }
        return false unless windows.dig(0, 0).to_s.match?(/\Awf-.*-#{Regexp.escape(run)}\z/)

        first = windows.find { |_, tag, mark| tag.empty? && mark == run }
        @firsts[id] = [first[3], run] if first
        true
      rescue CommandError => e
        raise unless e.stderr.match?(GONE)

        false
      end

      def session_name(label)
        project = @env["WF_PROJECT"] || File.basename(File.expand_path(@invocation_dir))
        "wf-#{project}-#{label}".gsub(/[^A-Za-z0-9_-]/, "_")
      end

      # inside: run with the env's TMUX and TMUX_PANE (always, for the host).
      def tmux(*args, stdin: nil, inside: @host)
        full = @socket ? ["-L", @socket, *args] : args
        out, err, code = @shell.call(*full, stdin: stdin, env: inside ? tmux_vars : Shell::UNSET)
        raise Unavailable, "tmux went away (tmux #{args.first}: killed by a signal)" if code.nil?
        raise CommandError.new(code, err.strip, "tmux #{args.first}: #{err.strip}") unless code.zero?

        out
      end

      def tmux_vars = { "TMUX" => @env["TMUX"], "TMUX_PANE" => @env["TMUX_PANE"] }

      def inside_tmux? = !@env["TMUX"].to_s.empty?

      # $TMUX is <socket_path>,<pid>,<session>; the run's server says its own
      # socket path (a format, not a target, so it can't miss).
      def same_server?
        here = @env["TMUX"].split(",").first
        there = tmux("display-message", "-p", "\#{socket_path}").chomp
        same_dir?(here, there)
      end

      def same_dir?(a, b)
        File.realpath(a.to_s) == File.realpath(b)
      rescue SystemCallError
        a == b
      end

      def quote(s) = "'#{s.to_s.gsub("'", %q('"'"'))}'"
    end
  end
end
