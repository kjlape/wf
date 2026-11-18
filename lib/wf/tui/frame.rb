# frozen_string_literal: true

require_relative "../views/inbox"
require_relative "../views/support"

module Wf
  module Tui
    # The screen as exactly height lines, each exactly width characters: what
    # the Painter writes and what tests read instead of a terminal. Pure and
    # gem-free. One character is one column (no wide-character handling).
    module Frame
      HELP = "up/down select  q quit"

      module_function

      def build(app, width:, height:)
        header = "wf  owner #{app.owner_key_id}  #{app.state_dir}"
        footer = app.error ? "error: #{app.error}" : HELP
        room = [height - 3, 0].max
        lines = [header, "", *rows(app, room), *Array.new(room - rows(app, room).size, ""), footer]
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
