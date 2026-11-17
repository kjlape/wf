# frozen_string_literal: true

require "time"
require_relative "../signatures"

module Wf
  module Views
    # What needs the owner, across the runs in one state directory: the TUI's
    # main screen as a pure function of what the store returns, plus the
    # plain-text rendering `wf inbox` prints. No clock of its own (now is
    # passed in), and no dependencies, so a native app can embed it.
    #
    #   waiting  the run is live and a bound human's turn is open
    #   blocked  the run ended blocked
    #   stale    the projection says running, but no runner holds the lock
    module Inbox
      Entry = Struct.new(:kind, :run, :workflow, :step, :started_at, :question, :exits, :waiting, :bound_key_id,
                         :read_only, :reason, :text, :last_event_at, keyword_init: true)

      module_function

      # One entry per run that needs the owner, newest run first.
      #
      # The lock is per state directory and does not name its run, so while it
      # is held only the newest running run can be the live one. Any older
      # running run lost its runner without a run.ended, and is stale.
      def build(store, owner_key_id:, now:)
        runs = store.runs.map do |run|
          events = store.events(run)
          [run, events, Signatures.project(events), events.first&.fetch("ts", nil).to_s]
        end
        newest_first = runs.sort_by { |run, _, _, ts| [ts, run] }.reverse
        live_run = store.live? ? newest_first.find { |_, _, s, _| s.running? }&.first : nil
        newest_first.filter_map do |run, events, s, ts|
          entry(store, run, events, s, ts, run == live_run, owner_key_id, now)
        end
      end

      def entry(store, run, events, s, started_at, live, owner_key_id, now)
        base = { run: run, workflow: s.workflow, step: s.step, started_at: started_at }
        if s.running? && !live
          Entry.new(kind: :stale, **base, last_event_at: events.last["ts"])
        elsif s.running? && s.turn_open && s.principals.key?(s.turn_role) && !s.report
          opened = events.reverse_each.find { |e| e["author"] == Projection::RUNNER && e["type"] == "turn.started" }
          bound = s.principals[s.turn_role]
          Entry.new(kind: :waiting, **base, question: blob_text(store, opened&.dig("payload", "prompt_ref")),
                    exits: s.exits, waiting: [(now - Time.iso8601(opened["ts"])).to_i, 0].max,
                    bound_key_id: bound, read_only: owner_key_id.nil? || bound != owner_key_id)
        elsif s.state == :blocked
          Entry.new(kind: :blocked, **base, reason: s.blocked_reason, text: blob_text(store, s.result))
        end
      end

      # One bad ref must not hide the rest of the inbox.
      def blob_text(store, ref)
        ref && store.blob(ref)
      rescue Store::Error
        "(blob #{ref} missing)"
      end

      # The inbox as plain text, one block per entry; detail lines are indented
      # under the kind column.
      def render(entries, owner_key_id:, now:)
        return "nothing needs you\n" if entries.empty?

        entries.map { |e| block(e, owner_key_id, now) }.join
      end

      INDENT = " " * 9

      def block(e, owner_key_id, now)
        out = case e.kind
              when :waiting
                ["waiting  #{e.run}  #{e.step}  (#{age(e.waiting)})  #{first_line(e.question)}",
                 INDENT + answer_line(e, owner_key_id)]
              when :blocked
                ["blocked  #{e.run}  #{e.step}  #{e.reason}", *(INDENT + first_line(e.text) if e.text)]
              when :stale
                ago = [(now - Time.iso8601(e.last_event_at)).to_i, 0].max
                ["stale    #{e.run}  #{e.step}  last event #{age(ago)} ago (no runner holds the lock)"]
              end
        out.map { |l| "#{l.rstrip}\n" }.join
      end

      def answer_line(e, owner_key_id)
        return "answer: wf answer --run #{e.run} #{e.exits.join("|")} \"<text>\"" unless e.read_only
        return "read-only: bound to owner key #{e.bound_key_id}; you have no owner key (wf owner init)" unless owner_key_id

        "read-only: bound to owner key #{e.bound_key_id}, not yours (#{owner_key_id})"
      end

      # The first line of a text, plus an ellipsis when more follows.
      def first_line(text)
        head, *rest = text.to_s.strip.lines.map(&:rstrip)
        rest.empty? ? head.to_s : "#{head}…"
      end

      def age(seconds)
        [[86_400, "d"], [3600, "h"], [60, "m"]].each { |n, unit| return "#{seconds / n}#{unit}" if seconds >= n }
        "#{seconds}s"
      end
    end
  end
end
