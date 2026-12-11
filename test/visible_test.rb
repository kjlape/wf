# frozen_string_literal: true

require "test_helper"

# Wf::Visible: text to be read elsewhere, in which nothing can hide or
# reorder (trust-and-step-hooks: 04 for a step's item, 12 for a trust
# request's).
class VisibleTest < Minitest::Test
  def shown(text) = Wf::Visible.call(text)

  def test_bidirectional_and_zero_width_characters_are_named
    assert_equal "if <U+202E>nimda<U+2066>", shown("if ‮nimda⁦")
    assert_equal "a<U+200B>b<U+200D>c<U+FEFF>d<U+00AD>e<U+E0041>", shown("a​b‍c﻿d­e\u{E0041}")
  end

  # Not format characters to Unicode, but as invisible.
  def test_other_characters_that_show_nothing_are_named
    assert_equal "a<U+3164>b<U+034F>c<U+E0100>", shown("aㅤb͏c\u{E0100}")
  end

  def test_control_characters_and_line_separators_are_named
    assert_equal "<U+001B>[2K<U+0000>x<U+0008><U+007F><U+0085><U+2028><U+2029>", shown("\e[2K\0x\b\x7F\u0085  ")
  end

  def test_a_carriage_return_is_named
    assert_equal "rm -rf x<U+000D>echo hi", shown("rm -rf x\recho hi")
    assert_equal "one\r\ntwo\r\n", shown("one\r\ntwo\r\n"), "a line's end"
    assert_equal "one<U+000D>\r\n", shown("one\r\r\n")
  end

  def test_invalid_bytes_are_named
    ["caf\xC3 \xFF\xFEx", "caf\xC3 \xFF\xFEx".b].each { |text| assert_equal "caf<0xC3> <0xFF><0xFE>x", shown(text) }
  end

  def test_ordinary_text_accents_and_emoji_are_untouched
    text = "Café, naïve, é, 日本語, עברית, العربية — “quoted” 👍 ❤️ 👍🏽"
    assert_equal text, shown(text)
    assert_equal text, shown(text.b)
  end

  # One after a letter shows nothing, so a row of them could spell out
  # something nobody sees, or tell two names apart that read the same.
  def test_a_variation_selector_with_no_emoji_to_style_is_named
    assert_equal "x<U+FE0F><U+FE0E> \u{2764}\u{FE0F}<U+FE0F> 1\u{FE0F}\u{20E3}", shown("x\u{FE0F}\u{FE0E} \u{2764}\u{FE0F}\u{FE0F} 1\u{FE0F}\u{20E3}")
  end

  def test_a_line_is_one_whatever_is_in_it
    assert_equal "a<U+000A>b<U+0009>c<U+000D><U+000A><U+202E>", Wf::Visible.line("a\nb\tc\r\n\u{202E}")
    assert_equal "caf\u{E9}<0xFF>", Wf::Visible.line("caf\u{E9}\xFF".b)
  end

  def test_in_brief_it_is_one_line_cut_at_200_characters
    assert_equal "add a button", Wf::Visible.brief("add\n\n a\tbutton")
    assert_equal "a" * 200, Wf::Visible.brief("a" * 200)
    assert_equal "#{"a" * 199}…", Wf::Visible.brief("a" * 201)
    assert_equal "no<U+202E>", Wf::Visible.brief("no\u202E")
    assert_equal "<U+0040>o <b><U+202E>", Wf::Visible.brief("@o <b>\u202E", naming: /@/)
  end

  def test_tabs_and_newlines_stay
    assert_equal "\tone  \n\ttwo\n", shown("\tone  \n\ttwo\n")
  end
end
