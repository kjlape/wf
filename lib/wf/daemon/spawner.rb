# frozen_string_literal: true

require "fileutils"
require_relative "../tui/start_run"

module Wf
  class Daemon
    # What a request may pass to the child it starts (D1): what the TUI's
    # launched runs get, plus the caller's herdr pane and wf's bin directory.
    ENV_KEYS = (Tui::StartRun::ENV_KEYS + %w[HERDR_ENV HERDR_WORKSPACE_ID WF_BIN_DIR]).freeze
    # Whoever started the daemon: the agent or script step it ran in (a
    # child is a runner, never an agent), and the herdr pane. Only a request
    # may give a child these, since the daemon serves every pane and project
    # on the machine. TMUX and TMUX_PANE no request gives either: a run never
    # takes its tmux server from its caller's (multiplexers D18).
    STARTER_ONLY = %w[WF_ROLE WF_RUN WF_STEP WF_WORKTREE WF_BASE WF_DAEMON_RUN
                      WF_PROJECT WF_BASE_BRANCH WF_CHECKOUT WF_WORKFLOW_DIR WF_EXPECT_DIGEST WF_WAITING_RUN
                      HERDR_ENV HERDR_WORKSPACE_ID HERDR_PANE_ID HERDR_TAB_ID TMUX TMUX_PANE].freeze

    # Set for a child that is to run one workflow alone, the one that was
    # approved: its digest (cycle trust-and-step-hooks 09).
    EXPECT_DIGEST = "WF_EXPECT_DIGEST"

    # Set for a child that is a run which waited for its workflow to be
    # trusted: which one (Waiting.id).
    WAITING_RUN = "WF_WAITING_RUN"

    # Set in every child's env: wf run and wf resume then know they are the
    # daemon's child, not in the owner's terminal (cycle detach 07).
    CHILD_MARK = "WF_DAEMON_CHILD"

    # Whether this process, with this env, is the daemon's child: it has the
    # mark, or a daemon from before the mark (wf upgraded under it) spawned
    # it: such a daemon runs, is its parent, and gave it WF_STATE_DIR. What a
    # run starts is neither: its parent is the runner, or the agent's tab.
    def self.child?(env)
      return true unless env[CHILD_MARK].to_s.empty?
      return false if env["WF_STATE_DIR"].to_s.empty?

      lock = Paths.new(env).lock
      lock_held?(lock) && File.read(lock).to_i == Process.ppid
    rescue SystemCallError
      false
    end

    # A request's env cut to ENV_KEYS, or nil when it is not an object of
    # strings (Process.spawn would raise on anything else).
    def self.request_env(request)
      env = request["env"] || {}
      return nil unless env.is_a?(Hash) && env.all? { |k, v| k.is_a?(String) && v.is_a?(String) }

      env.slice(*ENV_KEYS)
    end

    # Spawns the daemon's children (D1): `<wf_argv> <argv_tail>` in the run's
    # directory, leading its own process group, its output appended to log.
    class Spawner
      attr_reader :wf_argv

      def initialize(env:, wf_argv:)
        @env = env
        @wf_argv = wf_argv
      end

      # The child's whole environment: the daemon's, minus its starter's
      # pane and run (STARTER_ONLY), plus the request's subset (and the op's
      # own, such as WF_DAEMON_RUN), plus WF_STATE_DIR=root.
      def child_env(env, root:)
        @env.except(*STARTER_ONLY).merge(env).merge("WF_STATE_DIR" => root)
      end

      # Returns the child's pid. The caller waits for it.
      def spawn(argv_tail, dir:, env:, root:, log:)
        FileUtils.mkdir_p(File.dirname(log), mode: 0o700)
        Process.spawn(child_env(env, root: root).merge(CHILD_MARK => "1"), *@wf_argv, *argv_tail,
                      chdir: dir, pgroup: true, unsetenv_others: true,
                      in: File::NULL, out: [log, "a", 0o600], err: [:child, :out])
      end
    end
  end
end
