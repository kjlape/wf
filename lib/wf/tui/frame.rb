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
      PAUSED_HELP = Buttons.text(Buttons::PAUSED)
      STOP_HELP = Buttons.text(Buttons::STOP)
      FORM_HELP = Buttons.text(Buttons::FORM)
      REPLY_HELP = Buttons.text(Buttons::REPLY)
      REPLY_PICK_HELP = Buttons.text(Buttons::REPLY_PICK)
      BLOCKED_HELP = Buttons.text(Buttons::BLOCKED)
      DISMISS_HELP = Buttons.text(Buttons::DISMISS)
      START_HELP = Buttons.text(Buttons::START)
      RUNS_HELP = Buttons.text(Buttons::RUNS)
      RUN_HELP = Buttons.text(Buttons::RUN)
      RUN_STALE_HELP = Buttons.text(Buttons::RUN_STALE)
      PAGER_HELP = Buttons.text(Buttons::PAGER)
      OUTDATED = "wf changed on disk; R restarts"
      # On a live run's row whose runner is a terminal's, not the daemon's.
      TERMINAL = "[in a terminal]"
      UNTRUSTED = "workflow.rb not trusted; t reviews"
      TRUST_HELP = Buttons.text(Buttons::TRUST)
      FORM_BARS = { answer: Buttons::FORM, reply: Buttons::REPLY, dismiss: Buttons::DISMISS,
                    start: Buttons::START, stop: Buttons::STOP }.freeze
      BARS = { inbox: Buttons::INBOX, form: Buttons::FORM, runs: Buttons::RUNS, run: Buttons::RUN,
               pager: Buttons::PAGER }.freeze
      # What a tap on a notice or an error sends: the App drops the notice
      # and hides the error (App#hushed), and the buttons come back.
      ACK = :ack

      module_function

      # Under this many columns (a phone) each inbox and runs-list entry is
      # a first line, a detail line and a gap, so a fingertip can hit it.
      NARROW = 60

      # The body's lines, and the run id each line belongs to (nil: none),
      # for a tap on an entry.
      Body = Data.define(:lines, :owners)

      def build(app, width:, height:)
        header = header(app, width)
        footer = footer(app, width, height)
        room = room(footer, height)
        body = body(app, room, width).lines
        lines = [header, "", *body, *Array.new(room - body.size, ""), *footer.map(&:text)]
        lines = lines.first(height) if lines.size > height
        lines.map { |l| Text.fit(l, width) }
      end

      # The event a tap at a zero-based cell sends, as build lays the frame
      # out: a footer button's key, ACK on a notice or an error, an App::Pick
      # on an inbox or runs-list entry, else nil.
      def tap(app, tap, width:, height:)
        return nil if tap.row < 2

        footer = footer(app, width, height)
        room = room(footer, height)
        at = tap.row - 2
        return pick(app, room, width, at, tap.col) if at < room

        hit = footer[at - room]&.hits&.find { |from, to, _| tap.col >= from && tap.col < to }
        hit&.last
      end

      def room(footer, height) = [height - 2 - footer.size, 0].max

      def pick(app, room, width, at, col)
        return choose(app, room, width, at, col) if app.mode == :form
        return nil unless %i[inbox runs].include?(app.mode)

        run = body(app, room, width).owners[at]
        run && App::Pick.new(run: run)
      end

      def choose(app, room, width, at, col)
        _, row, exits = form_layout(app, room, width)
        return nil unless row == at

        exits.hits.find { |from, to, _| col >= from && col < to }&.last
      end

      def body(app, room, width)
        case app.mode
        when :form then Body.new(lines: form(app, room, width), owners: [])
        when :runs then runs(app, room, width)
        when :run then Body.new(lines: run(app, room), owners: [])
        when :pager then Body.new(lines: pager(app, room, width), owners: [])
        else rows(app, room, width)
        end
      end

      # The footer's rows: an error (until a tap hides it) or a notice alone, the resume or detach question
      # over its buttons, else the mode's bar (wrapped to the width). A bar's
      # first rows make way for a refusal in the form.
      def footer(app, width, height)
        return [Buttons::Row.new(text: "error: #{app.shown_error}", hits: [[0, width, ACK]])] if app.shown_error
        return [plain(confirm_line(app.confirm)), *Buttons.rows(confirm_bar(app.confirm), width)] if app.confirm
        return spare(Buttons.rows(form_bar(app), width), app, width, height) if app.mode == :form
        return [Buttons::Row.new(text: app.notice, hits: [[0, width, ACK]])] if app.notice

        Buttons.rows(bar(app), width)
      end

      # The bar's rows that leave room above them for the form's message and
      # the cursor's line; always the last one, with esc.
      def spare(rows, app, width, height)
        return rows unless app.form.message

        rows.last([height - 2 - wrap(app.form.message, width).size - 1, 1].max)
      end

      def bar(app)
        if app.mode == :inbox && app.selected_entry&.kind == :blocked then Buttons::BLOCKED
        elsif app.mode == :inbox && app.selected_entry&.kind == :stale then Buttons::STALE
        elsif app.mode == :inbox && app.selected_entry&.kind == :paused then Buttons::PAUSED
        elsif app.mode == :inbox && app.selected_entry&.terminal then Buttons::INBOX_TERMINAL
        elsif app.mode == :run && app.view&.header&.state == :stale then Buttons::RUN_STALE
        elsif app.mode == :run && app.view&.header&.terminal then Buttons::RUN_TERMINAL
        elsif app.mode == :runs && app.runs&.find { |r| r.run == app.runs_selected }&.terminal then Buttons::RUNS_TERMINAL
        elsif app.mode == :pager && app.pager&.trust then Buttons::TRUST
        else BARS.fetch(app.mode)
        end
      end

      # A reply with options has a picker, so its bar has tab. A draft to
      # bring back has its button before the last one, esc.
      def form_bar(app)
        f = app.form
        bar = f.options? ? Buttons::REPLY_PICK : FORM_BARS.fetch(f.kind)
        app.draft ? [*bar[0...-1], *Buttons::DRAFT, bar.last] : bar
      end

      def plain(text) = Buttons::Row.new(text: text, hits: [])

      def confirm_bar(c) = c.is_a?(App::ConfirmDetach) ? Buttons::CONFIRM_DETACH : Buttons::CONFIRM

      def confirm_line(c)
        return "detach #{c.run} to the daemon? (y/n)" if c.is_a?(App::ConfirmDetach)
        return "resume #{c.run}? (#{c.step}, last event #{Views.age(c.age)} ago)" unless c.paused?

        stamp = Time.iso8601(c.paused_at).getlocal.strftime("%Y-%m-%d %H:%M")
        "resume #{c.run}? (paused #{stamp} by the owner#{", #{c.why}" if c.why})"
      end

      # The owner key and the state directory, then live <n>. When stopping,
      # outdated, the daemon runs another wf, a hook is failing, untrusted or
      # behind, the line ends with the stop note, OUTDATED, the daemon note,
      # the hooks note, UNTRUSTED, then the pin note: the start is cut to make room for them, and live <n>
      # follows only when it fits. While stopping, live <n> is left out (the
      # stop note counts the runs).
      def header(app, width)
        base = "wf  owner #{app.owner_key_id}  #{app.state_dir}"
        m = app.machine
        live = app.live.positive? && !m&.stopping ? "  live #{app.live}" : ""
        notes = [(stopping(m) if m&.stopping), (OUTDATED if app.outdated), (daemon(m.version) if m&.version),
                 (hooks(m.hooks_failing) if m&.hooks_failing&.any?), (UNTRUSTED if app.untrusted), (behind(app.behind) if app.behind)].compact
        return base + live if notes.empty?

        tail = notes.map { |n| "  #{n}" }.join
        line = base + tail + live
        return line if line.length <= width

        base[0, [width - tail.length, 0].max] + tail
      end

      def behind(pin) = "workflow.rb pinned to wf #{pin}; wf migrate"
      def stopping(m) = "stopping#{" (#{m.why})" if m.why}: #{m.to_pause} to pause"
      def daemon(version) = "daemon wf #{version}: wf daemon restart"
      def hooks(names) = "#{names.size == 1 ? "hook #{names.first}" : "#{names.size} hooks"} failing: wf hooks"

      def narrow?(width) = width < NARROW

      # The entries that fit, scrolled so the selection is visible: one row
      # each, or on a narrow screen a first line, a detail line and a gap.
      def rows(app, room, width)
        return Body.new(lines: ["  nothing needs you"].first(room), owners: []) if app.entries.empty?

        blocks = app.entries.each_with_index.map do |e, i|
          mark = i == app.selected ? "> " : "  "
          lines = narrow?(width) ? ["#{mark}#{head(e)}", "    #{detail(e, app.now)}"] : [mark + row(e, app.now)]
          [e.run, lines]
        end
        blocks(blocks, app.selected || 0, room, width)
      end

      # Every run, newest first, under a title.
      def runs(app, room, width)
        list = app.runs || []
        return Body.new(lines: ["runs", "  loading…"].first(room), owners: []) if app.runs.nil?
        return Body.new(lines: ["runs", "  no runs yet"].first(room), owners: []) if list.empty?

        cells = list.map { |r| [r.run, r.workflow, r.state, r.step, "#{Views.age(r.age)} ago", (TERMINAL if r.terminal)] }
        lines = if narrow?(width)
                  cells.each_with_index.map do |c, i|
                    ["#{i == app.runs_index ? '> ' : '  '}#{c.first(2).join('  ')}", "    #{c.drop(2).compact.join('  ')}"]
                  end
                else
                  mark(Views::Run.table(cells), app.runs_index).map { |l| [l] }
                end
        listed = blocks(list.map(&:run).zip(lines), app.runs_index || 0, room - 1, width)
        Body.new(lines: ["runs", *listed.lines].first(room), owners: [nil, *listed.owners].first(room))
      end

      # Entries as [run, lines], each owning its lines (and, on a narrow
      # screen, the gap after them), scrolled so the index-th one shows.
      def blocks(blocks, index, room, width)
        room = [room, 0].max
        lines = []
        owners = []
        focus = 0
        blocks.each_with_index do |(run, ls), i|
          focus = lines.size + ls.size - 1 if i == index
          ls += [""] if narrow?(width)
          lines.concat(ls)
          owners.concat([run] * ls.size)
        end
        drop = [focus - room + 1, 0].max
        Body.new(lines: lines.drop(drop).first(room), owners: owners.drop(drop).first(room))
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
      # When that is not enough the text is cut, down to the cursor's line,
      # and then the rest, the rejection last (KEEP).
      def form(app, room, width) = form_layout(app, room, width).first

      # What a form's line is, the first kept longest when they don't all fit.
      KEEP = %i[refusal cursor message picker part gap text].freeze
      Line = Data.define(:kind, :text)

      # The form's lines, the row of its exit picker (nil: none shows), and
      # the picker as a Buttons::Row whose hits send App::Choose.
      def form_layout(app, room, width)
        f = app.form
        exits = picker(f)
        gap = Line.new(:gap, "")
        rest = []
        rest.push(gap, Line.new(:picker, exits.text)) if exits
        rest.push(gap, *fields(f)) if f.kind == :start && !f.fields.empty?
        rest.push(gap, *field_label(f).map { |l| Line.new(:part, l) }, *text_lines(app, width))
        rest.push(gap, *message_lines(f.message, width)) if f.message
        rest.push(gap, Line.new(:message, "submitting…")) if app.submit
        question = cut(wrap(f.shown, width), [room - 1 - rest.size, 0].max,
                       Text.wrap(Text.expand_tabs(f.shown), width).size)
        lines = squeeze([Line.new(:part, title(f)), *question.map { |l| Line.new(:text, l) }, *rest], room)
        [lines.map(&:text), lines.index { |l| l.kind == :picker }, exits]
      end

      # The lines that fit in room, in order, by KEEP. Of one kind the later
      # ones are kept, nearest the cursor, but a message's first ones.
      def squeeze(lines, room)
        ranked = lines.each_index.sort_by do |i|
          kind = lines[i].kind
          [KEEP.index(kind), kind == :message ? i : -i]
        end
        ranked.first([room, 0].max).sort.map { |i| lines[i] }
      end

      def title(f)
        case f.kind
        when :reply then "reply  #{f.run}  #{f.step}  #{f.role}"
        when :dismiss then "dismiss #{f.run}  #{f.step}  #{f.reason}"
        when :start then "new run"
        when :stop then "stop: pause every run; why?"
        else "answer  #{f.run}  #{f.step}"
        end
      end

      # The text being typed, the cursor at its end unless it's in a field.
      def text_lines(app, width)
        return wrap(app.text, width).map { |l| Line.new(:text, l) } if app.form.in_field?

        *above, last = wrap("#{app.text}_", width)
        [*above.map { |l| Line.new(:text, l) }, Line.new(:cursor, last)]
      end

      def message_lines(message, width)
        wrap(message, width).each_with_index.map { |l, i| Line.new(i.zero? ? :refusal : :message, l) }
      end

      # A start form's input fields, one line each, labels aligned; the
      # focused one has the cursor.
      def fields(f)
        pad = f.fields.map(&:length).max.to_i + 1
        f.fields.each_with_index.map do |n, i|
          Line.new(i == f.field ? :cursor : :part, "#{"#{n}:".ljust(pad)}  #{f.values[n]}#{"_" if i == f.field}")
        end
      end

      # A reply's text field says what it is when the question has options:
      # a note to the picked option, or the answer outside them (other).
      def field_label(f)
        return [] unless f.options?

        [f.other? ? "your answer" : "note (optional)"]
      end

      # A dismissal has no exits to pick, nor a reply to a question without
      # options; a start with no workflows shows none. A reply's choices are
      # its options, then other.
      def picker(f)
        label = { answer: "exit:  ", start: "workflow:  ", reply: "pick:  " }[f.kind]
        return nil if label.nil? || f.choices.empty? && f.kind != :answer

        cells = f.choices.each_with_index.map { |x, i| [i == f.choice ? "[#{x}]" : " #{x} ", App::Choose.new(index: i)] }
        row = Buttons.row(cells)
        Buttons::Row.new(text: label + row.text, hits: row.hits.map { |from, to, e| [from + label.length, to + label.length, e] })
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

      # An inbox entry on one row: its head, then its detail.
      def row(e, now) = [head(e), detail(e, now)].reject(&:empty?).join("  ")

      def head(e)
        case e.kind
        when :waiting
          ["waiting  #{e.run}  #{e.step}  (#{Views.age(e.waiting)})", ("[read-only]" if e.read_only)].compact.join("  ")
        when :asked
          ["asked    #{e.run}  #{e.step}  #{e.role} (#{Views.age(e.waiting)})", ("[read-only]" if e.read_only)]
            .compact.join("  ")
        when :blocked then "blocked  #{e.run}  #{e.step}  #{e.reason}"
        when :stale then "stale    #{e.run}  #{e.step}"
        when :paused then "paused   #{e.run}  #{e.step}"
        end
      end

      # The terminal tag on a run a terminal holds, the entry's text, then who
      # decided its latest fallback: step, if any.
      def detail(e, now)
        [(TERMINAL if e.terminal), detail_text(e, now).to_s, ("[#{e.decided}]" if e.decided)]
          .compact.reject(&:empty?).join("  ")
      end

      def detail_text(e, now)
        text = kind_text(e, now)
        e.not_resumed ? "#{text}; not resumed: #{e.not_resumed}" : text
      end

      def kind_text(e, now)
        case e.kind
        when :waiting then Views::Inbox.first_line(e.question)
        when :asked then [Views::Inbox.first_line(e.question), options_count(e.options.to_a)].compact.join("  ")
        when :blocked then Views::Inbox.first_line(e.text)
        when :stale
          ago = now ? [(now - Time.iso8601(e.last_event_at)).to_i, 0].max : 0
          "last event #{Views.age(ago)} ago (no runner; wf resume #{e.run})"
        when :paused then Views::Inbox.paused_text(e.paused_at, e.why, e.waiting)
        end
      end

      # An asked entry's options as a count; the form lists them.
      def options_count(options) = ("(#{options.size} options)" unless options.empty?)

      def fit(line, width) = Text.fit(line, width)
    end
  end
end
