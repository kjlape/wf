# frozen_string_literal: true

require "io/wait"
require "tty-reader"

module Wf
  module Tui
    # Keypresses from an IO as App events. next_event waits up to timeout
    # seconds for input, so the loop can poll the store between keys; nil
    # means no key (or one the App has no use for).
    class Input
      KEYS = { up: :up, down: :down, return: :enter, enter: :enter, ctrl_c: :quit }.freeze
      CHARS = { "q" => :quit, "\u0003" => :quit, "\r" => :enter, "\n" => :enter }.freeze

      def initialize(io)
        @io = io
        @reader = TTY::Reader.new(input: io, interrupt: :noop, track_history: false)
      end

      def next_event(timeout)
        return nil unless @io.wait_readable(timeout)
        return :quit if @io.eof?

        key = @reader.read_keypress(nonblock: true)
        key && (CHARS[key] || KEYS[@reader.console.keys[key]])
      end
    end
  end
end
