# frozen_string_literal: true

require "time"
require_relative "signatures"

module Wf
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
                       :read_only, :reason, :text, keyword_init: true)

    module_function

    # One entry per run that needs the owner, newest run first.
    def build(store, owner_key_id:, now:)
      live = store.live?
      store.runs.filter_map { |run| entry(store, run, store.events(run), live, owner_key_id, now) }
               .sort_by { |e| [e.started_at.to_s, e.run] }.reverse
    end

    def entry(store, run, events, live, owner_key_id, now)
      s = Signatures.project(events)
      base = { run: run, workflow: s.workflow, step: s.step, started_at: events.first&.fetch("ts", nil) }
      if s.running? && !live
        Entry.new(kind: :stale, **base)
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

    def blob_text(store, ref)
      ref && store.blob(ref)
    end

    # The inbox as plain text, one block per entry; detail lines are indented
    # under the kind column.
    def render(entries, owner_key_id:)
      return "nothing needs you\n" if entries.empty?

      entries.map { |e| block(e, owner_key_id) }.join
    end

    INDENT = " " * 9

    def block(e, owner_key_id)
      head, *rest = lines(e.question)
      out = case e.kind
            when :waiting
              ["waiting  #{e.run}  #{e.step}  (#{age(e.waiting)})  #{head}", *rest.map { |l| INDENT + l },
               INDENT + answer_line(e, owner_key_id)]
            when :blocked
              ["blocked  #{e.run}  #{e.step}  #{e.reason}", *lines(e.text).map { |l| INDENT + l }]
            when :stale
              ["stale    #{e.run}  #{e.step}  no live runner",
               "#{INDENT}the runner died; nothing will happen until you act"]
            end
      out.map { |l| "#{l.rstrip}\n" }.join
    end

    def answer_line(e, owner_key_id)
      return "answer: wf answer --run #{e.run} #{e.exits.join("|")} \"<text>\"" unless e.read_only
      return "read-only: bound to owner key #{e.bound_key_id}; you have no owner key (wf owner init)" unless owner_key_id

      "read-only: bound to owner key #{e.bound_key_id}, not yours (#{owner_key_id})"
    end

    def lines(text) = text.to_s.lines.map(&:chomp)

    def age(seconds)
      [[86_400, "d"], [3600, "h"], [60, "m"]].each { |n, unit| return "#{seconds / n}#{unit}" if seconds >= n }
      "#{seconds}s"
    end
  end
end
