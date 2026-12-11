# frozen_string_literal: true

module Wf
  # Text that came from elsewhere, for a person to read and act on: nothing in
  # it can hide or reorder. What shows nothing (control characters but newline
  # and tab, format characters, such as bidirectional controls and zero-width
  # ones, line separators, and a carriage return that ends no line) reads as
  # its code point, <U+202E>, and a byte that is not UTF-8 as <0xC3>. The rest
  # is as it was.
  module Visible
    # An emoji's variation selector (FE0E, FE0F) only says how it looks.
    HIDDEN = /\r(?!\n)|[[\p{Cc}\p{Cf}\p{Zl}\p{Zp}\p{Default_Ignorable_Code_Point}]&&[^\r\n\t︎️]]/

    module_function

    def call(text)
      utf8 = text.dup.force_encoding("UTF-8").scrub { |bytes| bytes.bytes.map { |b| format("<0x%02X>", b) }.join }
      utf8.gsub(HIDDEN) { |c| format("<U+%04X>", c.ord) }
    end
  end
end
