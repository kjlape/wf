# frozen_string_literal: true

module Wf
  module Tui
    # The footer's bars: each button names a key and what it does, and a tap
    # on it sends that key's event. A bar too wide for the screen wraps onto
    # more rows. Pure and gem-free; one character is one column.
    module Buttons
      Button = Data.define(:label, :event)
      # One row of a bar: its text, and hits as [from, to, event] with to
      # exclusive. A button's hit runs up to the next one's start, so the gap
      # after it is its own (a fingertip lands wide).
      Row = Data.define(:text, :hits)

      KEYS = { "up" => :up, "down" => :down, "enter" => :enter, "tab" => :tab, "esc" => :escape,
               "ctrl-s" => :submit, "ctrl-o" => :open, "ctrl-r" => :restore, "pgup" => :page_up, "pgdn" => :page_down,
               "home" => :home, "end" => :end }.freeze

      module_function

      # Buttons from labels; a label's first word is its key.
      def bar(*labels)
        labels.map do |l|
          key = l.split.first
          Button.new(label: l, event: KEYS.fetch(key) { key })
        end.freeze
      end

      def text(buttons) = buttons.map { |b| "[#{b.label}]" }.join(" ")

      def rows(buttons, width)
        lines = []
        buttons.each do |b|
          cell = "[#{b.label}]"
          lines << [] if lines.empty? || (lines.last.sum { |c, _| c.length + 1 } + cell.length > width)
          lines.last << [cell, b.event]
        end
        lines.map { |cells| row(cells) }
      end

      def row(cells)
        at = 0
        hits = cells.map do |cell, event|
          from = at
          at += cell.length + 1
          [from, at, event]
        end
        hits[-1][1] -= 1 unless hits.empty?
        Row.new(text: cells.map(&:first).join(" "), hits: hits)
      end

      INBOX = bar("up", "down", "enter answer", "v run", "r runs", "n new run", "S stop", "q quit")
      INBOX_TERMINAL = bar("up", "down", "enter answer", "D detach", "v run", "r runs", "n new run", "S stop", "q quit")
      STALE = bar("up", "down", "enter resume", "v run", "r runs", "n new run", "S stop", "q quit")
      PAUSED = bar("up", "down", "enter resume", "v run", "r runs", "n new run", "S stop", "q quit")
      BLOCKED = bar("up", "down", "enter read", "d dismiss", "v run", "r runs", "n new run", "q quit")
      FORM = bar("tab exit", "enter newline", "ctrl-o read all", "ctrl-s submit", "esc cancel")
      REPLY = bar("enter newline", "ctrl-o read all", "ctrl-s submit", "esc cancel")
      REPLY_PICK = bar("tab pick", "enter newline", "ctrl-o read all", "ctrl-s submit", "esc cancel")
      DISMISS = bar("enter newline", "ctrl-o read all", "ctrl-s dismiss", "esc cancel")
      STOP = bar("enter stop", "esc cancel")
      # On an answer or reply form while its run has a draft (App#draft).
      DRAFT = bar("ctrl-r bring back draft")
      START = bar("tab workflow", "up down field", "enter newline", "ctrl-s start", "esc cancel")
      RUNS = bar("up", "down", "enter view", "c clean", "n new run", "esc back", "q quit")
      RUNS_TERMINAL = bar("up", "down", "enter view", "D detach", "c clean", "n new run", "esc back", "q quit")
      RUN = bar("up", "down", "enter result", "a answer", "g tab", "c clean", "esc back", "q quit")
      RUN_STALE = bar("up", "down", "enter result", "r resume", "g tab", "c clean", "esc back", "q quit")
      RUN_TERMINAL = bar("up", "down", "enter result", "a answer", "D detach", "g tab", "c clean", "esc back", "q quit")
      PAGER = bar("up", "down", "pgup", "pgdn", "home", "end", "esc back", "q quit")
      TRUST = bar("up", "down", "pgdn", "t trust", "esc back", "q quit")
      CONFIRM = bar("y resume", "n cancel")
      CONFIRM_DETACH = bar("y detach", "n cancel")
    end
  end
end
