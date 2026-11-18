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
    assert_equal %i[up down enter quit quit], events("\e[A\e[B\rq\u0003")
  end

  def test_other_keys_are_ignored
    assert_equal [:down], events("x\e[B")
  end

  def test_no_input_within_the_timeout_is_nil
    assert_nil @input.next_event(0.01)
  end

  def test_end_of_input_quits
    @w.close
    assert_equal :quit, @input.next_event(0.01)
  end
end
