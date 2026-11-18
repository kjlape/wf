# frozen_string_literal: true

require_relative "../views/inbox"
require_relative "../views/support"

module Wf
  module Tui
    # The screen as exactly height lines, each exactly width characters: what
    # the Painter writes and what tests read instead of a terminal. Pure and
    # gem-free. One character is one column (no wide-character handling).
    module Frame
      HELP = "up/down select  enter answer  q quit"
      FORM_HELP = "tab exit  enter newline  ctrl-s submit  esc cancel"

      module_function

      def build(app, width:, height:)
        header = "wf  owner #{app.owner_key_id}  #{app.state_dir}"
        footer = if app.error then "error: #{app.error}"
                 elsif app.mode == :form then FORM_HELP
                 else app.notice || HELP
                 end
        room = [height - 3, 0].max
        body = app.mode == :form ? form(app, room, width) : rows(app, room)
        lines = [header, "", *body, *Array.new(room - body.size, ""), footer]
        lines = lines.first(height) if lines.size > height
        lines.map { |l| fit(l, width) }
      end

      # The rows that fit, scrolled so the selection is visible.
      def rows(app, room)
        return ["  nothing needs you"].first(room) if app.entries.empty?

        first = [(app.selected || 0) - room + 1, 0].max
        app.entries.each_with_index.drop(first).first(room).map do |e, i|
          (i == app.selected ? "> " : "  ") + row(e, app.now)
        end
      end

      # The form: its title, the question in full (wrapped), the exits, the
      # text with a cursor, and a rejection verbatim. When it does not fit, the
      # question is cut so the rest stays on screen.
      def form(app, room, width)
        f = app.form
        exits = f.exits.each_with_index.map { |x, i| i == f.choice ? "[#{x}]" : " #{x} " }.join(" ")
        rest = ["", "exit:  #{exits}", "", *wrap("#{app.text}_", width),
                *(["", *wrap(f.message, width)] if f.message), *(["", "submitting…"] if app.submit)]
        question = wrap(f.question, width).first([room - 1 - rest.size, 0].max)
        ["answer  #{f.run}  #{f.step}", *question, *rest].first(room)
      end

      def wrap(text, width)
        text.to_s.chomp.split("\n", -1).flat_map do |line|
          width.positive? && line.length > width ? line.scan(/.{1,#{width}}/) : [line]
        end
      end

      def row(e, now)
        case e.kind
        when :waiting
          ["waiting  #{e.run}  #{e.step}  (#{Views.age(e.waiting)})", ("[read-only]" if e.read_only),
           Views::Inbox.first_line(e.question)].compact.join("  ")
        when :blocked
          ["blocked  #{e.run}  #{e.step}  #{e.reason}", (Views::Inbox.first_line(e.text) if e.text)].compact.join("  ")
        when :stale
          ago = now ? [(now - Time.iso8601(e.last_event_at)).to_i, 0].max : 0
          "stale    #{e.run}  #{e.step}  last event #{Views.age(ago)} ago (no runner)"
        end
      end

      def fit(line, width) = line.gsub(/[[:cntrl:]]/, " ")[0, width].ljust(width)
    end
  end
end
