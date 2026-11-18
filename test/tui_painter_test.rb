# frozen_string_literal: true

require "test_helper"
require "wf/tui"

# Wf::Tui::Painter: the only escape-code writer. It overwrites, never clears.
class TuiPainterTest < Minitest::Test
  CLEAR = /\e\[[0-3]?J|\e\[2K|\ec/

  def setup
    @out = StringIO.new
    @painter = Wf::Tui::Painter.new(@out)
  end

  def test_a_frame_is_written_from_the_home_position
    @painter.paint(["ab", "cd"])
    assert_includes @out.string, "\e[1;1H"
    assert_includes @out.string, "ab\r\ncd"
    refute_match CLEAR, @out.string
  end

  def test_an_identical_frame_writes_nothing
    @painter.paint(["ab", "cd"])
    size = @out.string.size
    @painter.paint(["ab", "cd"])
    assert_equal size, @out.string.size
  end

  def test_a_changed_frame_writes_no_clear_screen_code
    @painter.paint(["ab", "cd"])
    @painter.paint(["ab", "ce"])
    assert_includes @out.string, "ab\r\nce"
    refute_match CLEAR, @out.string
  end

  def test_open_and_close_switch_screens_and_restore_the_cursor
    @painter.open
    @painter.close
    assert @out.string.start_with?("\e[?1049h")
    assert @out.string.end_with?("\e[?25h\e[?1049l")
    refute_match CLEAR, @out.string
  end
end
