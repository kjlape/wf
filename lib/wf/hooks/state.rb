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
      # writes it atomically (tmp + rename). A block that raises, or whose
      # thread is killed, writes nothing but what it saved (#save).
      def self.with(name, env)
        FileUtils.mkdir_p(dir(env), mode: 0o700)
        File.open(File.join(dir(env), "#{name}.lock"), File::RDWR | File::CREAT, 0o600) do |lock|
          lock.flock(File::LOCK_EX)
          state = new(read_data(name, env), path: path(name, env))
          result = yield state
          state.save
          result
        end
      end

      # The state as last written, without the lock: for showing, not changing.
      def self.read(name, env) = new(read_data(name, env))

      def self.read_data(name, env)
        JSON.parse(File.read(path(name, env), encoding: "UTF-8"))
      rescue Errno::ENOENT, JSON::ParserError
        {}
      end

      # path: where #save writes it; only .with, which holds the lock, gives one.
      def initialize(data, path: nil)
        @data = data.is_a?(Hash) ? data : {}
        @path = path
      end

      # Writes the state as it is now, so a pass killed later keeps it.
      def save
        return unless @path

        tmp = "#{@path}.tmp"
        File.write(tmp, "#{JSON.generate(@data)}\n", perm: 0o600)
        File.rename(tmp, @path)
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

      # Items (slice 02): key (a question's: <run>:<seq>@<project>) => {root,
      # ref, url, forwarded_at, kind}. root is the project's state root, the
      # run's real home. kind (Kinds::Kind#name) is left out for a question, as
      # before there were others.
      def items = @data["items"] ||= {}

      # Not forwarded (02b): key => the adapter's reason, for each item
      # the last forward phase to finish could not send. Not the
      # hook failing. Absent when empty.
      def not_forwarded = @data["not_forwarded"] || {}

      def not_forwarded=(refused)
        refused.empty? ? @data.delete("not_forwarded") : @data["not_forwarded"] = refused
      end

      # Closed (slice 05): the question ended and its remote item says so; the
      # item, kept so it is not forwarded again, is polled no more.
      def closed!(key, at:) = items[key]["closed_at"] = at

      # Gone: the adapter says the remote item was deleted. It is kept so its
      # question is not forwarded again, but neither polled nor closed, and
      # noted in ignored, with no author. An answer held on it stays held.
      GONE = "remote item deleted; no longer tracked"

      def gone!(key, at:)
        items[key]["gone_at"] = at
        ignore!(key, "gone", author: nil, why: GONE, at: at)
      end

      # The items still on their service and not closed, as key => item; not
      # the unfinished ones.
      def tracked = out.reject { |_, item| item["closed_at"] || item["gone_at"] }

      # Every item but the unfinished: those a forward left there when it
      # failed part way, as its adapter said. One is forwarded again until it's
      # whole, and no answer is taken on it before; it's closed as any other,
      # should what it's about end first.
      def out = items.reject { |_, item| item["unfinished"] && !item["closed_at"] }

      def unfinished!(key, **item) = forwarded!(key, **item)["unfinished"] = true

      def forwarded!(key, root:, ref:, url:, at:, kind: Kinds::Question::NAME)
        items[key] = { "root" => root, "ref" => ref, "url" => url, "forwarded_at" => at }
        items[key]["kind"] = kind unless kind == Kinds::Question::NAME
        items[key]
      end

      # Drafts: key => what was first tried to be sent as an item that isn't
      # out yet, for a kind whose next try must be the same.
      def drafts = @data["drafts"] ||= {}

      # Answers (slice 03). Ignored replies, newest last: [{key, author, why,
      # at}], at when wf noted it; the last IGNORED_KEPT. Each signal is
      # noted once: its id goes in its item's "noted". An item may also hold
      # "pending", an answer kept while its run isn't live ({text, pick, via,
      # at, since}, O4; decided again by each poll until it is recorded), and "first_seen", the first at wf saw for each 👍 whose
      # adapter timed it by the poll ("<comment_id> <by>" => at).
      IGNORED_KEPT = 20

      def ignored = @data["ignored"] || []
      def noted?(key, id) = items.dig(key, "noted")&.include?(id)

      def ignore!(key, id, author:, why:, at:)
        (items[key]["noted"] ||= []) << id
        @data["ignored"] = [*ignored, { "key" => key, "author" => author, "why" => why, "at" => at }].last(IGNORED_KEPT)
      end
    end
  end
end
