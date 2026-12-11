# frozen_string_literal: true

require "time"

module Wf
  module Hooks
    # A hook's health as `wf hooks` and `wf daemon status` show it (slice 11),
    # from its state file as last written. Every string they print about a
    # hook's health is here. Failing means `error` (the hook could not run);
    # a question the adapter refused (`not_forwarded`, 02b) leaves it ok.
    class Health
      NOTES = 3 # ignored replies, refused questions and waiting runs listed, each

      NONE = "none" # `wf daemon status` without hooks
      CONFIG_ERROR = "config error (wf hooks says what)"
      OK = "ok"
      NEVER_POLLED = "never polled"
      FAILING = "failing since %<since>s"
      FAILING_WHY = "failing since %<since>s: %<error>s"
      OPEN = "%<n>d open"
      HELD = "%<n>d held"
      LAST_POLL = "last poll %<ago>s ago"
      IGNORED = "ignored: %<author>s on %<run>s (%<why>s), %<ago>s ago"
      GONE = "%<run>s: %<why>s, %<ago>s ago" # a deleted remote item: no author
      NOT_FORWARDED = "not forwarded: %<run>s (%<why>s)"

      WAITING = %(waiting for trust: %<workflow>s "%<request>s" (%<project>s), %<ago>s ago)

      # waiting: the [request, run]s of Waiting that the hook asks for trust for.
      def initialize(state, now:, waiting: [])
        @state = state
        @now = now
        @waiting = waiting
      end

      def failing? = !@state.error.nil?
      def polled? = !@state.last_poll.nil?

      # `wf daemon status`: ok, never polled, or failing since 10:42.
      def summary
        return format(FAILING, since: since) if failing?

        polled? ? OK : NEVER_POLLED
      end

      # `wf hooks`: summary with the error, or ok with counts and last poll.
      def detail
        return format(FAILING_WHY, since: since, error: @state.error) if failing?
        return NEVER_POLLED unless polled?

        open = @state.items.values.reject { |i| i["closed_at"] || i["gone_at"] }
        held = @state.items.values.count { |i| i["pending"] }
        parts = [format(OPEN, n: open.size)]
        parts << format(HELD, n: held) if held.positive?
        parts << format(LAST_POLL, ago: ago(@state.last_poll))
        "#{OK}  #{parts.join(", ")}"
      end

      # The lines under a hook in `wf hooks`: its last ignored replies, then
      # the first questions not forwarded, then the first runs waiting.
      def notes
        ignored.last(NOTES).map do |i|
          format(i["author"] ? IGNORED : GONE, author: i["author"], run: Hooks.run_of(i["key"]), why: i["why"], ago: ago(i["at"]))
        end + @state.not_forwarded.first(NOTES).map { |key, why| format(NOT_FORWARDED, run: Hooks.run_of(key), why: why) } +
          @waiting.first(NOTES).map { |request, run| waiting_for_trust(request, run) }
      end

      private

      def waiting_for_trust(request, run)
        workflow, words, project = [run["workflow"], run["request"], request["project"]].map { |text| Visible.brief(text) }
        format(WAITING, workflow: workflow, request: words, project: project, ago: ago(run["at"]))
      end

      # 03 adds the state's `ignored` ([{key, author, why, at}]).
      def ignored = @state.respond_to?(:ignored) ? @state.ignored || [] : []

      def ago(iso)
        Views.age([(@now - Time.iso8601(iso.to_s)).to_i, 0].max)
      rescue ArgumentError
        "?"
      end

      # 10:42 today, else 2026-12-09 10:42 (local time).
      def since
        t = Time.iso8601(@state.failing_since.to_s).localtime
        t.strftime(t.to_date == @now.localtime.to_date ? "%H:%M" : "%Y-%m-%d %H:%M")
      rescue ArgumentError
        "?"
      end
    end
  end
end
