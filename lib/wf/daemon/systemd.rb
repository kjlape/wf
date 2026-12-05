# frozen_string_literal: true

require "open3"
require_relative "../config"

module Wf
  class Daemon
    # The systemd user unit (D9). Every systemctl call goes through run:
    # ->(*argv) { [out, err, status] }, so tests pass a recorder and never
    # touch systemd. 07 adds install!, uninstall! and the unit's text.
    class Systemd
      UNIT = "wf-daemon.service"
      RUN = ->(*argv) { Open3.capture3(*argv) }

      def initialize(env:, run: RUN)
        @env = env
        @run = run
      end

      def unit_path
        base = @env["XDG_CONFIG_HOME"]
        base = File.join(Config.home(@env), ".config") if base.nil? || base.empty?
        File.join(base, "systemd", "user", UNIT)
      end

      def installed? = File.file?(unit_path)

      # [out, err, status] of `systemctl --user start wf-daemon.service`.
      def start = systemctl("start", UNIT)

      private

      def systemctl(*args) = @run.call("systemctl", "--user", *args)
    end
  end
end
