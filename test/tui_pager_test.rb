# frozen_string_literal: true

require "test_helper"
require "wf/tui"

# The blob pager: it scrolls a blob longer than the screen, and the last line
# is reachable. The App learns the screen size from App::Resize.
class TuiPagerTest < Minitest::Test
  App = Wf::Tui::App
  E = Wf::Views::Inbox::Entry
  V = Wf::Views::Run
  NOW = Time.utc(2026, 11, 17, 12, 0, 0)
  REF = "b" * 64
  TEXT = (1..50).map { |i| "line #{i}" }.join("\n") << "\n"

  def pager(text = TEXT, height: 10, width: 60)
    entry = E.new(kind: :blocked, run: "r-1", step: "verify", reason: "exit_escalate")
    view = V::View.new(header: V::Header.new(run: "r-1", workflow: "fix", state: :blocked, step: "verify", turns: 2),
                       steps: [V::Step.new(step: "verify", by: "script tests", outcome: "escalate", duration: 1, ref: REF)],
                       sessions: [], anomalies: [], tail: [])
    App.new(owner_key_id: "k", state_dir: "/s")
       .update(App::Resize.new(height: height, width: width))
       .update(App::Poll.new(entries: [entry], now: NOW)).update("v")
       .update(App::Poll.new(entries: [entry], now: NOW, view: view))
       .update(:enter).update(App::Loaded.new(ref: REF, text: text))
  end

  def frame(app) = Wf::Tui::Frame.build(app, width: app.width, height: app.height)
  def keys(app, *events) = events.reduce(app) { |a, e| a.update(e) }
  def body(app) = frame(app).map(&:rstrip).grep(/\Aline /)

  def test_it_opens_at_the_top
    assert_equal "line 1", body(pager).first
    assert_equal 6, body(pager).size, "10 rows less the header, gap, title and footer"
  end

  def test_down_scrolls_one_line_and_up_stops_at_the_top
    assert_equal "line 3", body(keys(pager, :down, :down)).first
    assert_equal "line 1", body(keys(pager, :down, :up, :up)).first
  end

  def test_end_reaches_the_last_line_and_down_stops_there
    a = pager.update(:end)
    assert_equal "line 50", body(a).last
    assert_equal a.pager.top, a.update(:down).pager.top
    assert_equal "line 50", body(keys(pager, *Array.new(60, :down))).last
  end

  def test_page_down_space_page_up_and_home
    assert_equal "line 7", body(pager.update(:page_down)).first
    assert_equal "line 7", body(pager.update(" ")).first
    assert_equal "line 1", body(keys(pager, :page_down, :page_up)).first
    assert_equal "line 1", body(keys(pager, :end, :home)).first
    assert_equal "line 50", body(pager.update("G")).last
    assert_equal "line 1", body(keys(pager, "G", "g")).first
  end

  def test_long_lines_wrap_so_nothing_is_cut
    a = pager("#{"x" * 25}\nline 2\n", width: 10, height: 20)
    lines = frame(a).map(&:rstrip)
    assert_equal %w[xxxxxxxxxx xxxxxxxxxx xxxxx], lines.grep(/\Ax+\z/)
  end

  def test_the_title_says_where_you_are
    assert_includes frame(pager.update(:down)).map(&:rstrip), "r-1  verify  lines 2-7 of 50"
  end

  def test_a_shorter_screen_keeps_the_last_line_reachable
    a = pager.update(:end).update(App::Resize.new(height: 6, width: 60))
    assert_equal "line 50", body(a.update(:end)).last
  end

  def test_a_blob_shorter_than_the_screen_does_not_scroll
    a = pager("one\ntwo\n")
    assert_equal 0, keys(a, :down, :end, :page_down).pager.top
  end
end
