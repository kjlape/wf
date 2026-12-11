# frozen_string_literal: true

require "test_helper"
require "wf/tui"

# The footer is a bar of tappable buttons, each sending the key it names;
# on a narrow screen the bar wraps onto more rows and the body gives way.
class TuiButtonsTest < Minitest::Test
  Tap = Wf::Tui::Input::Tap
  F = Wf::Tui::Frame
  NOW = Time.utc(2026, 1, 1)

  def app(entries = [], **opts)
    Wf::Tui::App.new(owner_key_id: "k", state_dir: "/s", **opts)
                .update(Wf::Tui::App::Poll.new(entries: entries, now: NOW))
  end

  def tap(a, row, col, width: 80, height: 10) = F.tap(a, Tap.new(row: row, col: col), width: width, height: height)

  def col_of(line, text) = line.index(text) + 1

  def test_the_inbox_footer_is_buttons
    assert_equal "[up] [down] [enter answer] [v run] [r runs] [n new run] [S stop] [q quit]", F::HELP
  end

  def test_tapping_a_button_sends_its_key
    footer = F.build(app, width: 80, height: 10).last
    assert_equal "q", tap(app, 9, col_of(footer, "q quit"))
    assert_equal :down, tap(app, 9, col_of(footer, "down"))
    assert_equal :enter, tap(app, 9, col_of(footer, "enter answer"))
  end

  def test_the_gap_after_a_button_belongs_to_it
    footer = F.build(app, width: 80, height: 10).last
    assert_equal :up, tap(app, 9, footer.index("[down]") - 1)
  end

  def test_a_tap_off_the_buttons_is_nothing
    assert_nil tap(app, 3, 5)
    assert_nil tap(app, 9, 79)
  end

  def test_a_narrow_screen_wraps_the_bar_and_the_body_gives_way
    lines = F.build(app, width: 30, height: 10)
    assert_equal ["[up] [down] [enter answer]", "[v run] [r runs] [n new run]", "[S stop] [q quit]"], lines.last(3).map(&:rstrip)
    assert_equal 10, lines.size
    assert_equal "q", tap(app, 9, 11, width: 30)
    assert_equal "S", tap(app, 9, 2, width: 30)
    assert_equal "r", tap(app, 8, 10, width: 30)
  end

  def test_tapping_a_notice_clears_it
    a = app.with(notice: "done")
    event = tap(a, 9, 0)
    refute_nil event
    assert_nil a.update(event).notice
  end

  def failing(a, error = "boom") = a.update(Wf::Tui::App::Poll.new(entries: nil, now: NOW, error: error))

  def test_tapping_an_error_hides_it_and_brings_the_buttons_back
    a = failing(app)
    assert_equal "error: boom", F.build(a, width: 80, height: 10).last.rstrip
    a = a.update(tap(a, 9, 0))
    assert_equal F::HELP, F.build(a, width: 80, height: 10).last.rstrip
  end

  def test_a_hidden_error_stays_hidden_while_polls_repeat_it
    a = failing(app)
    a = failing(a.update(tap(a, 9, 0)))
    assert_equal F::HELP, F.build(a, width: 80, height: 10).last.rstrip
  end

  def test_a_new_error_or_the_same_one_after_a_good_poll_shows_again
    a = failing(app)
    a = a.update(tap(a, 9, 0))
    assert_equal "error: bang", F.build(failing(a, "bang"), width: 80, height: 10).last.rstrip
    again = failing(a.update(Wf::Tui::App::Poll.new(entries: [], now: NOW)))
    assert_equal "error: boom", F.build(again, width: 80, height: 10).last.rstrip
  end

  def test_tapping_an_error_on_the_form_hides_it_and_keeps_the_text
    form = Wf::Tui::App::Form.new(run: "r-1", step: "s", question: "ok?", exits: %w[yes no])
    a = failing(app.with(mode: :form, form: form, text: "hi"))
    a = a.update(tap(a, 9, 0))
    assert_equal "hi", a.text
    assert_equal F::FORM_HELP, F.build(a, width: 80, height: 10).last.rstrip
  end

  def test_the_resume_question_has_yes_and_no_buttons
    stale = Wf::Views::Inbox::Entry.new(kind: :stale, run: "r-3", step: "build", last_event_at: (NOW - 240).iso8601)
    a = app([stale]).update(:enter)
    lines = F.build(a, width: 80, height: 10).map(&:rstrip)
    assert_equal "resume r-3? (build, last event 4m ago)", lines[-2]
    assert_equal "[y resume] [n cancel]", lines[-1]
    assert_equal "y", tap(a, 9, 2)
    assert_equal "n", tap(a, 9, 13)
  end

  def test_the_form_bar_submits_and_cancels
    form = Wf::Tui::App::Form.new(run: "r-1", step: "s", question: "ok?", exits: %w[yes no])
    a = app.with(mode: :form, form: form)
    footer = F.build(a, width: 80, height: 10).last
    assert_equal :submit, tap(a, 9, col_of(footer, "ctrl-s"))
    assert_equal :escape, tap(a, 9, col_of(footer, "esc"))
    assert_equal :open, tap(a, 9, col_of(footer, "ctrl-o"))
  end

  def test_the_pager_reaches_its_last_line_on_a_narrow_screen
    text = (1..30).map { |i| "line #{i}" }.join("\n")
    a = app.with(mode: :pager, height: 10, width: 30, pager: Wf::Tui::App::Pager.new(title: "t", text: text))
    lines = F.build(a.update(:end), width: 30, height: 10).map(&:rstrip)
    assert_includes lines, "line 30"
  end

  class Recorder
    attr_reader :frames

    def initialize = @frames = []
    def size = [10, 80]
    def open = nil
    def close = nil
    def paint(lines) = @frames << lines
  end

  # Cycle detach 10: the bars of a run a terminal holds name D, and the
  # detach question's bar is y detach, n cancel.
  def test_the_detach_bars
    assert_equal "[up] [down] [enter view] [D detach] [c clean] [n new run] [esc back] [q quit]",
                 Wf::Tui::Buttons.text(Wf::Tui::Buttons::RUNS_TERMINAL)
    assert_equal "[up] [down] [enter result] [a answer] [D detach] [g tab] [c clean] [esc back] [q quit]",
                 Wf::Tui::Buttons.text(Wf::Tui::Buttons::RUN_TERMINAL)
    assert_equal "[y detach] [n cancel]", Wf::Tui::Buttons.text(Wf::Tui::Buttons::CONFIRM_DETACH)
  end

  def test_tapping_d_detach_sends_d
    entry = Wf::Views::Inbox::Entry.new(kind: :waiting, run: "r-1", step: "approve", question: "Ship?", exits: %w[done],
                                        waiting: 60, bound_key_id: "k", read_only: false, terminal: true)
    a = app([entry])
    lines = F.build(a, width: 80, height: 10)
    row = lines.index { |l| l.include?("[D detach]") }
    assert_equal "D", tap(a, row, col_of(lines[row], "D detach"))
    asked = a.update("D")
    footer = F.build(asked, width: 80, height: 10).last
    assert_equal "y", tap(asked, 9, col_of(footer, "y detach"))
  end

  def test_the_loop_turns_a_tap_into_its_key
    Dir.mktmpdir do |dir|
      clock = Wf::FakeClock.new
      store = Wf::Store.new(File.join(dir, ".wf"), clock: clock)
      r, w = IO.pipe
      col = F::HELP.index("q quit") + 1
      w.write("\e[<0;#{col + 1};10M")
      code = Wf::Tui.run(store: store, owner_key_id: "k", input: Wf::Tui::Input.new(r), painter: Recorder.new,
                         clock: clock, interval: 1)
      assert_equal 0, code
    end
  end
end
