# frozen_string_literal: true

require "json"

module Wf
  class Daemon
    # Whether the daemon runs another wf than this one (cycle daemon 11):
    # after `wf self-update` or bin/install the daemon keeps the old one
    # until `wf daemon restart`. The comparison is the caller's, since an
    # old daemon can't know what was installed after it started.
    #
    # A wf is its version and, installed, its build label (the commit, with
    # +dirty), so two installs of one version tell apart. The label is
    # compared only when both sides have one: a checkout has none, and a
    # daemon.json from before version_line says only the version.
    module Version
      module_function

      # The daemon daemon.json describes, while its lock is held.
      Running = Data.define(:pid, :version, :build)

      def running(env)
        paths = Paths.new(env)
        return nil unless Daemon.lock_held?(paths.lock)

        json = JSON.parse(File.read(paths.json))
        return nil unless json["version"].is_a?(String)

        Running.new(pid: json["pid"], version: json["version"], build: build_of(json["version_line"]))
      rescue Errno::ENOENT, JSON::ParserError
        nil
      end

      # The build label in a `wf --version` line, or nil (a checkout's).
      def build_of(line)
        line.to_s[/\Awf \S+ \(([^,\s)]+), installed /, 1]
      end

      # "0.3.0 (56140f1)", or the version alone without a label.
      def label(version, build) = build ? "#{version} (#{build})" : version

      def same?(version, build, current: VERSION, current_build: Wf.build)
        version == current && (build.nil? || current_build.nil? || build == current_build)
      end

      # The running daemon's wf (label) when it is not this one, else nil
      # (no daemon, or the same wf). Reads daemon.json, not the socket, so a
      # screen that repaints often (the TUI's top line) can call it.
      def other(env, current: VERSION, current_build: Wf.build)
        theirs = running(env) or return nil
        label(theirs.version, theirs.build) unless same?(theirs.version, theirs.build, current: current,
                                                                                        current_build: current_build)
      end

      # What `wf daemon status` adds to the daemon's version: nil when it is
      # this wf's.
      def note(theirs, build: nil, current: VERSION, current_build: Wf.build)
        return nil if theirs.nil? || same?(theirs, build, current: current, current_build: current_build)

        "this wf is #{label(current, current_build)}: wf daemon restart"
      end

      # The build of the daemon that answered `pid`, from daemon.json.
      def build_for(env, pid)
        theirs = running(env)
        theirs.build if theirs && theirs.pid == pid
      end
    end
  end
end
