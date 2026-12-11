# frozen_string_literal: true

require "json"
require "fileutils"

module Wf
  module Hooks
    # A hook's bookkeeping (P4): $XDG_STATE_HOME/wf/hooks/<name>.json, which
    # question went to which remote item, and the hook's health. Bookkeeping,
    # not history: nothing of it goes in a run's log. A lost or unreadable
    # file reads empty; the adapters' embedded keys keep a re-forward from
    # making a second item. Times are ISO 8601 strings.
    class State
      def self.dir(env) = File.join(Project.state_home(env), "hooks")
      def self.path(name, env) = File.join(dir(env), "#{name}.json")

      # Yields the hook's state while holding the flock on <name>.lock, then
      # writes it atomically (tmp + rename). A block that raises writes
      # nothing.
      def self.with(name, env)
        FileUtils.mkdir_p(dir(env), mode: 0o700)
        File.open(File.join(dir(env), "#{name}.lock"), File::RDWR | File::CREAT, 0o600) do |lock|
          lock.flock(File::LOCK_EX)
          state = read(name, env)
          result = yield state
          state.write(path(name, env))
          result
        end
      end

      # The state as last written, without the lock: for showing, not changing.
      def self.read(name, env)
        new(JSON.parse(File.read(path(name, env))))
      rescue Errno::ENOENT, JSON::ParserError
        new({})
      end

      def initialize(data)
        @data = data.is_a?(Hash) ? data : {}
      end

      def write(path)
        tmp = "#{path}.tmp"
        File.write(tmp, "#{JSON.generate(@data)}\n", perm: 0o600)
        File.rename(tmp, path)
      end

      # Health (slice 02): the last pass that ran to its end, the error that
      # makes the hook failing, and when it started failing.
      def last_poll = @data["last_poll"]
      def error = @data["error"]
      def failing_since = @data["failing_since"]

      def failed!(reason, at)
        @data["error"] = reason
        @data["failing_since"] ||= at
      end

      def ok! = @data["error"] = @data["failing_since"] = nil
      def polled!(at) = @data["last_poll"] = at

      # Items (slice 02): key (<run>:<seq>@<project>) => {root, ref, url,
      # forwarded_at}. root is the project's state root, the run's real home.
      def items = @data["items"] ||= {}

      # Not forwarded (02b): key => the adapter's reason, for each open
      # question the last forward phase to finish could not send. Not the
      # hook failing. Absent when empty.
      def not_forwarded = @data["not_forwarded"] || {}

      def not_forwarded=(refused)
        refused.empty? ? @data.delete("not_forwarded") : @data["not_forwarded"] = refused
      end

      def forwarded!(key, root:, ref:, url:, at:)
        items[key] = { "root" => root, "ref" => ref, "url" => url, "forwarded_at" => at }
      end
    end
  end
end
