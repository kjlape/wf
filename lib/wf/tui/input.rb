# frozen_string_literal: true

require "io/wait"
require "tty-reader"

module Wf
  module Tui
    # Keypresses from an IO as App events: a symbol for a key the App knows,
    # or the character itself for a printable one (so "q" is text in the
    # form, and quits only on the inbox). next_event waits up to timeout
    # seconds for input, so the loop can poll the store between keys; nil
    # means no key (or one the App has no use for).
    #
    # With the Painter's tap reporting on, a press of the first button (a
    # tap, on a touch screen) comes out as a Tap at its zero-based cell, and
    # the wheel (a swipe, on most touch terminals) as :up and :down.
    # Releases, drags and other buttons are nothing.
    class Input
      Tap = Data.define(:row, :col)
      MOUSE = /\A\e\[<(\d+);(\d+);(\d+)([Mm])\z/
      WHEEL = { 64 => :up, 65 => :down }.freeze

      KEYS = { up: :up, down: :down, left: :left, right: :right, return: :enter, enter: :enter, tab: :tab,
               backspace: :backspace, ctrl_h: :backspace, escape: :escape, ctrl_s: :submit, ctrl_o: :open, ctrl_r: :restore, ctrl_c: :quit,
               page_up: :page_up, page_down: :page_down, home: :home, end: :end }.freeze
      CHARS = { "\u0003" => :quit, "\r" => :enter, "\n" => :enter, "\b" => :backspace, "\u007F" => :backspace }.freeze

      # Keypresses are read as UTF-8 whatever the locale: under C or POSIX
      # (or no LANG, as under systemd or a bare SSH session) the IO's
      # external encoding would be US-ASCII, and a non-ASCII key would raise.
      def initialize(io)
        io.set_encoding(Encoding::UTF_8)
        @io = io
        @reader = TTY::Reader.new(input: io, interrupt: :noop, track_history: false)
      end

      def next_event(timeout)
        return nil unless @io.wait_readable(timeout)
        return :quit if @io.eof?

        key = @reader.read_keypress(nonblock: true)
        return nil unless key

        return mouse(*Regexp.last_match.captures) if key.match(MOUSE)

        CHARS[key] || KEYS[@reader.console.keys[key]] || (key if key.match?(/\A[[:print:]]\z/))
      end

      private

      def mouse(button, col, row, kind)
        button = button.to_i
        return nil unless kind == "M"
        return WHEEL[button] if button >= 64
        return nil unless button.zero?

        Tap.new(row: row.to_i - 1, col: col.to_i - 1)
      end
    end
  end
end
