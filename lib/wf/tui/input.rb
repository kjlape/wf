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
    class Input
      KEYS = { up: :up, down: :down, left: :left, right: :right, return: :enter, enter: :enter, tab: :tab,
               backspace: :backspace, ctrl_h: :backspace, escape: :escape, ctrl_s: :submit, ctrl_o: :open, ctrl_c: :quit,
               page_up: :page_up, page_down: :page_down, home: :home, end: :end }.freeze
      CHARS = { "\u0003" => :quit, "\r" => :enter, "\n" => :enter, "\b" => :backspace, "\u007F" => :backspace }.freeze

      def initialize(io)
        @io = io
        @reader = TTY::Reader.new(input: io, interrupt: :noop, track_history: false)
      end

      def next_event(timeout)
        return nil unless @io.wait_readable(timeout)
        return :quit if @io.eof?

        key = @reader.read_keypress(nonblock: true)
        return nil unless key

        CHARS[key] || KEYS[@reader.console.keys[key]] || (key if key.match?(/\A[[:print:]]\z/))
      end
    end
  end
end
