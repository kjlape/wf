# frozen_string_literal: true

require "fileutils"
require_relative "../project"

module Wf
  class Daemon
    # Where the daemon's own state lives (cycle daemon D2): the only place
    # these paths are spelled. $XDG_STATE_HOME/wf/daemon/, mode 0700.
    class Paths
      # sockaddr_un's sun_path holds 108 bytes, the last one a NUL.
      SOCKET_MAX = 107

      attr_reader :dir

      # dir: an explicit daemon dir in place of the state home's (tests,
      # StopFlag's staged requests).
      def initialize(env, dir: nil)
        @dir = dir || File.join(Project.state_home(env), "daemon")
      end

      def lock = File.join(@dir, "daemon.lock")
      def json = File.join(@dir, "daemon.json")
      def socket = File.join(@dir, "daemon.sock")
      def log = File.join(@dir, "daemon.log")
      def held_dir = File.join(@dir, "held")
      def logs_dir = File.join(@dir, "logs")
      def stop = File.join(@dir, "stop.json")
      # The agent variables the daemon was started with (EnvRecord).
      def agent_env = File.join(@dir, "agent-env.json")
      # Held (shared) by each wf daemon stop while it waits on runs.
      def stopping = File.join(@dir, "stopping.lock")

      # Creates the directory (0700), refusing a socket path too long to bind.
      def prepare!
        if socket.bytesize > SOCKET_MAX
          raise Error, "wf: the daemon's socket path is over #{SOCKET_MAX} bytes: #{socket} " \
                       "(set a shorter XDG_STATE_HOME)"
        end

        FileUtils.mkdir_p(@dir, mode: 0o700)
        File.chmod(0o700, @dir)
        self
      end
    end
  end
end
