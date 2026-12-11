# frozen_string_literal: true

module Wf
  # Text that came from elsewhere, for a person to read and act on: nothing in
  # it can hide or reorder. What shows nothing (control characters but newline
  # and tab, format characters, such as bidirectional controls and zero-width
  # ones, line separators, a carriage return that ends no line, and a variation
  # selector with no emoji to style) reads as its code point, <U+202E>, and a
  # byte that is not UTF-8 as <0xC3>. The rest is as it was.
  module Visible
    # The selectors FE0E and FE0F only say how the emoji or keycap they're in
    # looks.
    HIDDEN = /
      \r(?!\n) |
      [[\p{Cc}\p{Cf}\p{Zl}\p{Zp}\p{Default_Ignorable_Code_Point}]&&[^\r\n\t\u{FE0E}\u{FE0F}]] |
      (?<!\p{Extended_Pictographic})[\u{FE0E}\u{FE0F}](?!\u{20E3})
    /x

    module_function

    def call(text)
      utf8 = text.dup.force_encoding("UTF-8").scrub { |bytes| bytes.bytes.map { |b| format("<0x%02X>", b) }.join }
      utf8.gsub(HIDDEN) { |c| name(c) }
    end

    # text as one line, for a name: its line ends and tabs are named too.
    def line(text) = call(text).gsub(/[\r\n\t]/) { |c| name(c) }

    # text as one short line, to say which it is; naming: a Regexp for more
    # characters that are to be named.
    def brief(text, longest: 200, naming: nil)
      text = text.gsub(/\s+/, " ")
      text = "#{text[0, longest - 1]}…" if text.length > longest
      line(naming ? text.gsub(naming) { |c| name(c) } : text)
    end

    def name(char) = format("<U+%04X>", char.ord)
  end
end
