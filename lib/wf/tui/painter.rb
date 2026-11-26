# frozen_string_literal: true

require "tty-cursor"
require "tty-screen"

module Wf
  module Tui
    # The only code that writes escape codes. It homes the cursor and
    # overwrites every line, never clears, and skips a frame identical to the
    # last one it wrote.
    class Painter
      ALT_ON = "\e[?1049h"
      ALT_OFF = "\e[?1049l"
      # Report presses with their cell (1000), in the SGR form (1006), so a
      # tap on a touch terminal reaches Input.
      TAPS_ON = "\e[?1000h\e[?1006h"
      TAPS_OFF = "\e[?1006l\e[?1000l"

      def initialize(out)
        @out = out
        @last = nil
      end

      # [height, width]
      def size = TTY::Screen.size

      def open = write(ALT_ON, TAPS_ON, TTY::Cursor.hide)
      def close = write(TAPS_OFF, TTY::Cursor.show, ALT_OFF)

      def paint(lines)
        return if lines == @last

        @last = lines
        write(TTY::Cursor.move_to(0, 0), lines.join("\r\n"))
      end

      private

      def write(*parts)
        @out.print(*parts)
        @out.flush
      end
    end
  end
end
