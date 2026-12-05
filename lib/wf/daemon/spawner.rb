# frozen_string_literal: true

require "fileutils"
require_relative "../tui/start_run"

module Wf
  class Daemon
    # What a request may pass to the child it starts (D1): what the TUI's
    # launched runs get, plus the caller's herdr pane and wf's bin directory.
    ENV_KEYS = (Tui::StartRun::ENV_KEYS + %w[HERDR_ENV HERDR_WORKSPACE_ID WF_BIN_DIR]).freeze
    # Set for an agent's commands only; a child is a runner, never an agent.
    AGENT_ONLY = %w[WF_ROLE WF_RUN WF_STEP WF_WORKTREE WF_BASE WF_DAEMON_RUN].freeze

    # Spawns the daemon's children (D1): `<wf_argv> <argv_tail>` in the run's
    # directory, leading its own process group, its output appended to log.
    class Spawner
      attr_reader :wf_argv

      def initialize(env:, wf_argv:)
        @env = env
        @wf_argv = wf_argv
      end

      # The child's whole environment: the daemon's, minus agent-only
      # variables, plus the request's subset (and the op's own, such as
      # WF_DAEMON_RUN), plus WF_STATE_DIR=root.
      def child_env(env, root:)
        @env.except(*AGENT_ONLY).merge(env).merge("WF_STATE_DIR" => root)
      end

      # Returns the child's pid. The caller waits for it.
      def spawn(argv_tail, dir:, env:, root:, log:)
        FileUtils.mkdir_p(File.dirname(log), mode: 0o700)
        Process.spawn(child_env(env, root: root), *@wf_argv, *argv_tail,
                      chdir: dir, pgroup: true, unsetenv_others: true,
                      in: File::NULL, out: [log, "a", 0o600], err: [:child, :out])
      end
    end
  end
end
