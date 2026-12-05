# frozen_string_literal: true

require "json"
require "securerandom"
require "fileutils"
require_relative "../clock"
require_relative "../project"

module Wf
  module Daemon
    # The stop request (overview D5): `<daemon state>/stop.json`, which every
    # runner, terminal or daemon child, reads at its step boundaries. A
    # request from another boot is not a request, so a stop cut short by a
    # reboot never outlives it.
    class StopFlag
      BOOT_ID = "/proc/sys/kernel/random/boot_id"

      # This boot's id, or "" where the kernel has none (which matches "").
      def self.boot_id(path = BOOT_ID)
        File.read(path).strip
      rescue SystemCallError
        ""
      end

      # dir: the daemon's state dir (default `$XDG_STATE_HOME/wf/daemon`);
      # boot_id and clock are injectable for tests.
      def initialize(env, dir: nil, boot_id: nil, clock: Clock.new)
        @dir = dir || File.join(Project.state_home(env), "daemon")
        @boot_id = boot_id
        @clock = clock
      end

      def path = File.join(@dir, "stop.json")

      # The request ({id:, why:, at:, by:, boot_id:}), or nil when there is
      # none, it can't be read, or it is another boot's.
      def request
        data = JSON.parse(File.read(path))
        return unless data.is_a?(Hash) && data["boot_id"].to_s == current_boot

        { id: data["id"], why: data["why"], at: data["at"], by: data["by"], boot_id: data["boot_id"] }
      rescue SystemCallError, JSON::ParserError
        nil
      end

      # Writes the request atomically and returns it.
      def write!(why:, id: nil)
        req = { id: id || "s-#{SecureRandom.hex(2)}", why: why, at: @clock.now.utc.iso8601, by: "owner",
                boot_id: current_boot }
        FileUtils.mkdir_p(@dir, mode: 0o700)
        tmp = "#{path}.#{Process.pid}.tmp"
        File.write(tmp, "#{JSON.generate(req)}\n")
        File.rename(tmp, path)
        req
      end

      def clear! = FileUtils.rm_f(path)

      private

      def current_boot = @boot_id ||= self.class.boot_id
    end
  end
end
