# frozen_string_literal: true

require "time"
require_relative "../signatures"
require_relative "support"
require_relative "run"

module Wf
  module Views
    # What needs the owner, across the runs in one state directory: the TUI's
    # main screen as a pure function of what the store returns, plus the
    # plain-text rendering `wf inbox` prints. No clock of its own (now is
    # passed in), and no dependencies, so a native app can embed it.
    #
    #   waiting  the run is waiting on the owner (Views.waiting_on_owner)
    #   asked    an agent in the run asked the owner a question (Views.asked_of_owner)
    #   blocked  the run ended blocked, and the owner has not dismissed it
    #   stale    the projection says running, but no runner holds this run's lock
    #   paused   the runner stopped for the owner (run.paused, cycle daemon D4);
    #            waiting is then the step's "owner" or "question", or nil
    #
    # not_resumed: why the daemon could not carry a stale or paused run on.
    # terminal: a waiting or asked run's runner is a terminal's, not the
    # daemon's (Views.in_terminal?); held, build's argument, says which runs
    # the daemon holds.
    # opened_by: the id of the event that asks the owner, which an answer to
    # what the entry shows names: a waiting run's turn.started,
    # an asked one's question.asked.
    module Inbox
      Entry = Struct.new(:kind, :run, :workflow, :step, :started_at, :question, :exits, :waiting, :bound_key_id,
                         :read_only, :reason, :text, :last_event_at, :role, :decided, :paused_at, :why,
                         :not_resumed, :terminal, :options, :opened_by, keyword_init: true)

      module_function

      # One entry per run that needs the owner, newest run first.
      def build(store, owner_key_id:, now:, held: nil)
        runs = Views.load_runs(store)
        newest_first = runs.sort_by { |run, _, _, ts| [ts, run] }.reverse
        live = Views.live_runs(store, runs.map { |run, _, s, ts| [run, s, ts] })
        waiting = Views.waiting_on_owner(store, runs).to_h { |w| [w.run, w] }
        asked = Views.asked_of_owner(store, runs).to_h { |a| [a.run, a] }
        newest_first.filter_map do |run, events, s, ts|
          entry(store, run, events, s, ts, live.include?(run), waiting[run], owner_key_id, now, asked[run],
                terminal: Views.in_terminal?(store, run, held))
        end
      end

      def entry(store, run, events, s, started_at, live, waiting, owner_key_id, now, asked = nil, terminal: false)
        base = { run: run, workflow: s.workflow, step: s.step, started_at: started_at, decided: decided(events, s, now) }
        if s.running? && !live
          Entry.new(kind: :stale, **base, last_event_at: events.last["ts"], not_resumed: s.not_resumed&.[](:reason))
        elsif s.state == :paused
          Entry.new(kind: :paused, **base, paused_at: s.paused[:at], why: s.paused[:why], waiting: s.paused[:waiting],
                    not_resumed: s.not_resumed&.[](:reason))
        elsif waiting
          bound = waiting.bound_key_id
          Entry.new(kind: :waiting, **base, question: waiting.question, exits: waiting.exits,
                    waiting: [(now - Time.iso8601(waiting.opened_at)).to_i, 0].max,
                    bound_key_id: bound, read_only: owner_key_id.nil? || bound != owner_key_id, terminal: terminal,
                    opened_by: waiting.turn)
        elsif asked
          Entry.new(kind: :asked, **base, step: asked.step, role: asked.role, question: asked.question,
                    options: asked.options,
                    waiting: [(now - Time.iso8601(asked.asked_at)).to_i, 0].max, bound_key_id: asked.bound_key_id,
                    read_only: owner_key_id.nil? || asked.bound_key_id != owner_key_id, terminal: terminal,
                    opened_by: asked.id)
        elsif s.state == :blocked && !s.dismissed
          Entry.new(kind: :blocked, **base, reason: s.blocked_reason, text: blocked_text(store, s))
        end
      end

      # Who decided the run's latest step whose script has a fallback
      # (Run::Step#decided), or nil.
      def decided(events, s, now)
        return unless events.any? { |e| e["type"] == "step.entered" && e.dig("payload", "fallback") }

        Run.steps(events, s, now).reverse_each.lazy.filter_map(&:decided).first
      end

      # A halt's message says why better than the last result does.
      def blocked_text(store, s) = s.halt_message || blob_text(store, s.result)

      def blob_text(store, ref) = Views.blob_text(store, ref)

      # The inbox as plain text, one block per entry; detail lines are indented
      # under the kind column.
      def render(entries, owner_key_id:, now:)
        return "nothing needs you\n" if entries.empty?

        entries.map { |e| block(e, owner_key_id, now) }.join
      end

      INDENT = " " * 9
      TERMINAL_TAG = "[in a terminal]  "

      def block(e, owner_key_id, now)
        out = case e.kind
              when :waiting
                ["waiting  #{e.run}  #{e.step}  (#{age(e.waiting)})  #{TERMINAL_TAG if e.terminal}#{first_line(e.question)}",
                 INDENT + answer_line(e, owner_key_id)]
              when :asked
                ["asked    #{e.run}  #{e.step}  #{e.role} (#{age(e.waiting)})  #{TERMINAL_TAG if e.terminal}" \
                 "#{first_line(e.question)}",
                 *Views.option_lines(e.options.to_a).map { |l| "#{INDENT}  #{l}" },
                 *reply_lines(e, owner_key_id).map { |l| INDENT + l }]
              when :blocked
                ["blocked  #{e.run}  #{e.step}  #{e.reason}", *(INDENT + first_line(e.text) if e.text)]
              when :stale
                ago = [(now - Time.iso8601(e.last_event_at)).to_i, 0].max
                ["stale    #{e.run}  #{e.step}  last event #{age(ago)} ago (no runner holds this run; wf resume #{e.run})"]
              when :paused
                ["paused   #{e.run}  #{e.step}  #{paused_text(e.paused_at, e.why, e.waiting)}; wf daemon resume #{e.run}"]
              end
        out << INDENT + "not resumed: #{e.not_resumed}" if e.not_resumed
        out << INDENT + e.decided if e.decided
        out.map { |l| "#{l.rstrip}\n" }.join
      end

      # When and why a run was paused, as the inbox, the run view and the TUI
      # say it: "2026-12-04 08:58 by the owner (maintenance)", in local time.
      def paused_text(at, why, waiting = nil)
        stamp = Time.iso8601(at).getlocal.strftime("%Y-%m-%d %H:%M")
        "#{stamp} by the owner#{" (#{why})" if why}#{" (waiting on the owner)" if waiting}"
      end

      def answer_line(e, owner_key_id)
        return "answer: wf answer --run #{e.run} #{e.exits.join("|")} \"<text>\"" unless e.read_only

        read_only_line(e, owner_key_id)
      end

      # A question with options gets two (cycle structured-questions 02,
      # owner decision 10): its --pick command, then the plain reply.
      def reply_lines(e, owner_key_id)
        return [read_only_line(e, owner_key_id)] if e.read_only

        first, other = reply_commands(e.run, e.options)
        ["reply: #{first}", *("   or: #{other}" if other)]
      end

      # The wf reply commands that answer a run's question: with options,
      # the --pick one first, then the plain one.
      def reply_commands(run, options)
        plain = "wf reply --run #{run} \"<text>\""
        options.to_a.empty? ? [plain] : ["wf reply --run #{run} --pick <n> [\"<note>\"]", plain]
      end

      def read_only_line(e, owner_key_id)
        return "read-only: bound to owner key #{e.bound_key_id}; you have no owner key (wf owner init)" unless owner_key_id

        "read-only: bound to owner key #{e.bound_key_id}, not yours (#{owner_key_id})"
      end

      # The first line of a text, plus an ellipsis when more follows.
      def first_line(text)
        head, *rest = text.to_s.strip.lines.map(&:rstrip)
        rest.empty? ? head.to_s : "#{head}…"
      end

      def age(seconds) = Views.age(seconds)
    end
  end
end
