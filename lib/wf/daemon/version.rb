# frozen_string_literal: true

require "json"

module Wf
  class Daemon
    # Whether the daemon runs another wf than this one (cycle daemon 11):
    # after `wf self-update` the daemon keeps the old one until
    # `wf daemon restart`. The comparison is the caller's, since an old
    # daemon can't know what was installed after it started.
    module Version
      module_function

      # The running daemon's version when it is not `current`, else nil (no
      # daemon, or the same wf). Reads daemon.json, not the socket, so a
      # screen that repaints often (the TUI's top line) can call it.
      def other(env, current: VERSION)
        paths = Paths.new(env)
        return nil unless Daemon.lock_held?(paths.lock)

        theirs = JSON.parse(File.read(paths.json))["version"]
        theirs if theirs.is_a?(String) && theirs != current
      rescue Errno::ENOENT, JSON::ParserError
        nil
      end

      # What `wf daemon status` adds to the daemon's version: nil when it is
      # this wf's.
      def note(theirs, current: VERSION)
        "this wf is #{current}: wf daemon restart" unless theirs.nil? || theirs == current
      end
    end
  end
end
