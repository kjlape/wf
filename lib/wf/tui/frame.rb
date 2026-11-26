# frozen_string_literal: true

require_relative "../views/inbox"
require_relative "../views/run"
require_relative "../views/support"
require_relative "text"
require_relative "buttons"

module Wf
  module Tui
    # The screen as exactly height lines, each exactly width characters: what
    # the Painter writes and what tests read instead of a terminal. Pure and
    # gem-free. One character is one column (no wide-character handling).
    module Frame
      HELP = Buttons.text(Buttons::INBOX)
      STALE_HELP = Buttons.text(Buttons::STALE)
      FORM_HELP = Buttons.text(Buttons::FORM)
      REPLY_HELP = Buttons.text(Buttons::REPLY)
      BLOCKED_HELP = Buttons.text(Buttons::BLOCKED)
      DISMISS_HELP = Buttons.text(Buttons::DISMISS)
      START_HELP = Buttons.text(Buttons::START)
      RUNS_HELP = Buttons.text(Buttons::RUNS)
      RUN_HELP = Buttons.text(Buttons::RUN)
      RUN_STALE_HELP = Buttons.text(Buttons::RUN_STALE)
      PAGER_HELP = Buttons.text(Buttons::PAGER)
      OUTDATED = "wf changed on disk; R restarts"
      UNTRUSTED = "workflow.rb not trusted; t reviews"
      TRUST_HELP = Buttons.text(Buttons::TRUST)
      FORM_BARS = { answer: Buttons::FORM, reply: Buttons::REPLY, dismiss: Buttons::DISMISS,
                    start: Buttons::START }.freeze
      BARS = { inbox: Buttons::INBOX, form: Buttons::FORM, runs: Buttons::RUNS, run: Buttons::RUN,
               pager: Buttons::PAGER }.freeze
      # What a tap on a notice or an error sends: the App drops the notice
      # and hides the error (App#hushed), and the buttons come back.
      ACK = :ack

      module_function

      def build(app, width:, height:)
        header = header(app, width)
        footer = footer(app, width)
        room = [height - 2 - footer.size, 0].max
        body = case app.mode
               when :form then form(app, room, width)
               when :runs then runs(app, room)
               when :run then run(app, room)
               when :pager then pager(app, room, width)
               else rows(app, room)
               end
        lines = [header, "", *body, *Array.new(room - body.size, ""), *footer.map(&:text)]
        lines = lines.first(height) if lines.size > height
        lines.map { |l| Text.fit(l, width) }
      end

      # The event a tap at a zero-based cell sends, as build lays the frame
      # out: a footer button's key, ACK on a notice or an error, else nil.
      def tap(app, tap, width:, height:)
        footer = footer(app, width)
        row = footer[tap.row - [height - 2 - footer.size, 0].max - 2] if tap.row >= 2
        hit = row&.hits&.find { |from, to, _| tap.col >= from && tap.col < to }
        hit&.last
      end

      # The footer's rows: an error (until a tap hides it) or a notice alone, the resume question
      # over its buttons, else the mode's bar (wrapped to the width).
      def footer(app, width)
        return [Buttons::Row.new(text: "error: #{app.shown_error}", hits: [[0, width, ACK]])] if app.shown_error
        return [plain(confirm_line(app.confirm)), *Buttons.rows(Buttons::CONFIRM, width)] if app.confirm
        return Buttons.rows(FORM_BARS.fetch(app.form.kind), width) if app.mode == :form
        return [Buttons::Row.new(text: app.notice, hits: [[0, width, ACK]])] if app.notice

        Buttons.rows(bar(app), width)
      end

      def bar(app)
        if app.mode == :inbox && app.selected_entry&.kind == :blocked then Buttons::BLOCKED
        elsif app.mode == :inbox && app.selected_entry&.kind == :stale then Buttons::STALE
        elsif app.mode == :run && app.view&.header&.state == :stale then Buttons::RUN_STALE
        elsif app.mode == :pager && app.pager&.trust then Buttons::TRUST
        else BARS.fetch(app.mode)
        end
      end

      def plain(text) = Buttons::Row.new(text: text, hits: [])

      def confirm_line(c) = "resume #{c.run}? (#{c.step}, last event #{Views.age(c.age)} ago)"

      # The owner key and the state directory, then live <n>. When outdated or
      # untrusted, the line ends with OUTDATED, then UNTRUSTED: the start is
      # cut to make room for them, and live <n> follows only when it fits.
      def header(app, width)
        base = "wf  owner #{app.owner_key_id}  #{app.state_dir}"
        live = app.live.positive? ? "  live #{app.live}" : ""
        notes = [(OUTDATED if app.outdated), (UNTRUSTED if app.untrusted)].compact
        return base + live if notes.empty?

        tail = notes.map { |n| "  #{n}" }.join
        line = base + tail + live
        return line if line.length <= width

        base[0, [width - tail.length, 0].max] + tail
      end

      # The rows that fit, scrolled so the selection is visible.
      def rows(app, room)
        return ["  nothing needs you"].first(room) if app.entries.empty?

        window(app.entries.each_with_index.map { |e, i| (i == app.selected ? "> " : "  ") + row(e, app.now) },
               app.selected || 0, room)
      end

      # Every run, newest first, under a title.
      def runs(app, room)
        list = app.runs || []
        return ["runs", "  loading…"].first(room) if app.runs.nil?
        return ["runs", "  no runs yet"].first(room) if list.empty?

        lines = Views::Run.table(list.map { |r| [r.run, r.workflow, r.state, r.step, "#{Views.age(r.age)} ago"] })
        lines = mark(lines, app.runs_index)
        ["runs", *window(lines, app.runs_index || 0, room - 1)].first(room)
      end

      # The run view: the header block stays put; the steps, sessions,
      # anomalies and event tail below it scroll to keep the selected step
      # row visible.
      def run(app, room)
        v = app.view
        return ["loading #{app.viewing}…"].first(room) unless v

        fixed = [*Views::Run.header_lines(v.header), ""]
        rows = [*Views::Run.step_rows(v.steps), *Views::Run.question_rows(v.question)]
        rest = v.steps.empty? ? ["steps", "  none yet"] : ["steps", *mark(rows, app.row)]
        Views::Run.sections_after_steps(v).each { |s| rest.push("", *s) }
        avail = room - fixed.size
        return [*fixed, *rest].first(room) if avail <= 0

        [*fixed, *window(rest, v.steps.empty? ? 0 : app.row + 1, avail)]
      end

      # The blob under a title saying which lines show.
      def pager(app, room, width)
        p = app.pager
        lines = p.lines(width)
        shown = lines.drop(p.top).first([room - 1, 0].max)
        ["#{p.title}  lines #{shown.empty? ? 0 : p.top + 1}-#{p.top + shown.size} of #{lines.size}", *shown].first(room)
      end

      # The form: its title, the question in full (wrapped), the exits, the
      # text with a cursor, and a rejection verbatim. When it does not fit, the
      # question is cut so the rest stays on screen, and its last visible line
      # says how to read all of it (as many lines as the pager will show).
      def form(app, room, width)
        f = app.form
        exits = f.exits.each_with_index.map { |x, i| i == f.choice ? "[#{x}]" : " #{x} " }.join(" ")
        # A reply has no exits to pick.
        picker = case f.kind
                 when :answer then ["", "exit:  #{exits}"]
                 when :start then f.exits.empty? ? [] : ["", "workflow:  #{exits}"]
                 else []
                 end
        rest = [*picker, "", *wrap("#{app.text}_", width),
                *(["", *wrap(f.message, width)] if f.message), *(["", "submitting…"] if app.submit)]
        question = cut(wrap(f.question, width), [room - 1 - rest.size, 0].max,
                       Text.wrap(Text.expand_tabs(f.question), width).size)
        title = case f.kind
                when :reply then "reply  #{f.run}  #{f.step}  #{f.role}"
                when :dismiss then "dismiss #{f.run}  #{f.step}  #{f.reason}"
                when :start then "new run"
                else "answer  #{f.run}  #{f.step}"
                end
        [title, *question, *rest].first(room)
      end

      def wrap(text, width) = Text.wrap(text, width)

      def cut(lines, room, total)
        return lines if lines.size <= room
        return [] unless room.positive?

        [*lines.first(room - 1), "[ctrl-o reads all #{total} lines]"]
      end

      # The selected line's two-space indent becomes "> ".
      def mark(lines, index)
        lines.each_with_index.map { |l, i| i == index ? "> #{l[2..]}" : l }
      end

      # The lines that fit in room, scrolled so line index is visible.
      def window(lines, index, room)
        return [] unless room.positive?

        lines.drop([index - room + 1, 0].max).first(room)
      end

      def row(e, now)
        case e.kind
        when :waiting
          ["waiting  #{e.run}  #{e.step}  (#{Views.age(e.waiting)})", ("[read-only]" if e.read_only),
           Views::Inbox.first_line(e.question)].compact.join("  ")
        when :asked
          ["asked    #{e.run}  #{e.step}  #{e.role} (#{Views.age(e.waiting)})", ("[read-only]" if e.read_only),
           Views::Inbox.first_line(e.question)].compact.join("  ")
        when :blocked
          ["blocked  #{e.run}  #{e.step}  #{e.reason}", (Views::Inbox.first_line(e.text) if e.text)].compact.join("  ")
        when :stale
          ago = now ? [(now - Time.iso8601(e.last_event_at)).to_i, 0].max : 0
          "stale    #{e.run}  #{e.step}  last event #{Views.age(ago)} ago (no runner; wf resume #{e.run})"
        end
      end

      def fit(line, width) = Text.fit(line, width)
    end
  end
end
