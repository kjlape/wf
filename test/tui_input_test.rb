# frozen_string_literal: true

require "test_helper"
require "wf/tui"

# Wf::Tui::Input: keypress bytes on an IO come out as App events.
class TuiInputTest < Minitest::Test
  def setup
    @r, @w = IO.pipe
    @input = Wf::Tui::Input.new(@r)
  end

  def teardown
    [@r, @w].each { |io| io.close unless io.closed? }
  end

  def events(bytes)
    @w.write(bytes)
    Array.new(bytes.size) { @input.next_event(0) }.compact
  end

  def test_keys_map_to_events
    assert_equal [:up, :down, :enter, "q", :quit], events("\e[A\e[B\rq\u0003")
  end

  def test_form_keys_map_to_events
    assert_equal %i[left right tab backspace backspace submit restore escape], events("\e[D\e[C\t\x7F\b\x13\x12\e")
  end

  def test_printable_characters_come_out_as_themselves
    assert_equal ["x", " ", "Q", "é"], events("x Q\u00e9")
  end

  # Under a C or POSIX locale (or none, as under systemd or a bare SSH
  # session) Ruby's default external encoding is US-ASCII, and so is a new
  # IO's; keypresses are still read as UTF-8.
  def test_a_non_ascii_key_comes_out_as_itself_under_a_c_locale
    external = Encoding.default_external
    Encoding.default_external = Encoding::US_ASCII
    r, w = IO.pipe
    w.write("é")
    assert_equal "é", Wf::Tui::Input.new(r).next_event(0)
  ensure
    Encoding.default_external = external
    [r, w].each { |io| io&.close }
  end

  def test_other_control_keys_are_ignored
    assert_equal [:down], events("\x01\e[B")
  end

  def test_a_tap_comes_out_as_a_zero_based_tap
    assert_equal [Wf::Tui::Input::Tap.new(row: 4, col: 11)], events("\e[<0;12;5M")
  end

  def test_a_release_motion_or_other_button_is_ignored
    assert_equal [:down], events("\e[<0;12;5m\e[<32;3;3M\e[<2;1;1M\e[B")
  end

  def test_the_wheel_moves_up_and_down
    assert_equal %i[up down], events("\e[<64;1;1M\e[<65;1;1M")
  end

  def test_no_input_within_the_timeout_is_nil
    assert_nil @input.next_event(0.01)
  end

  def test_end_of_input_quits
    @w.close
    assert_equal :quit, @input.next_event(0.01)
  end
end
