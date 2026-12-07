# frozen_string_literal: true

require "test_helper"
require "wf/tui"

# Wf::Tui::Frame.build in form mode.
class TuiFormFrameTest < Minitest::Test
  E = Wf::Views::Inbox::Entry
  NOW = Time.utc(2026, 11, 17, 12, 0, 0)

  def form(question: "Deliver it?\nOr send it back with changes?\n")
    entry = E.new(kind: :waiting, run: "r-1", step: "approve", question: question, exits: %w[approve changes],
                  waiting: 60, bound_key_id: "k", read_only: false)
    Wf::Tui::App.new(owner_key_id: "k", state_dir: "/s")
                .update(Wf::Tui::App::Poll.new(entries: [entry], now: NOW)).update(:enter)
  end

  def frame(app, width: 60, height: 16) = Wf::Tui::Frame.build(app, width: width, height: height)

  def test_the_form_shows_the_question_in_full_the_exits_and_the_text
    a = "ab\ncd".chars.reduce(form.update(:tab)) { |s, c| s.update(c == "\n" ? :enter : c) }
    lines = frame(a).map(&:rstrip)
    assert_equal 16, lines.size
    assert_includes lines, "answer  r-1  approve"
    assert_includes lines, "Deliver it?"
    assert_includes lines, "Or send it back with changes?"
    assert_includes lines, "exit:   approve  [changes]"
    assert_includes lines, "ab"
    assert_includes lines, "cd_"
    assert_equal Wf::Tui::Frame::FORM_HELP, frame(a, width: 80).last.rstrip
  end

  def test_a_long_question_line_wraps
    lines = frame(form(question: "x" * 25), width: 10).map(&:rstrip)
    assert_equal %w[xxxxxxxxxx xxxxxxxxxx xxxxx], lines.grep(/\Ax+\z/)
  end

  def test_a_rejection_is_shown_verbatim
    msg = "wf: the run is not live.\nwf: nothing was recorded."
    a = form.update(:submit).update(Wf::Tui::App::Answered.new(result: Wf::Actions::Answer::Rejected.new(code: 67, message: msg)))
    lines = frame(a).map(&:rstrip)
    assert_includes lines, "wf: the run is not live."
    assert_includes lines, "wf: nothing was recorded."
  end

  def test_a_short_screen_keeps_the_exits_and_text_and_cuts_the_question
    lines = frame(form(question: (1..20).map { |i| "q#{i}" }.join("\n")), height: 8, width: 80)
    assert_equal 8, lines.size
    assert(lines.any? { |l| l.start_with?("exit:") })
    assert(lines.any? { |l| l.start_with?("_") })
  end

  # A reply form for a question with options (cycle structured-questions 04).
  def offered(question: "Tabs or spaces for the config file?")
    options = [{ label: "Spaces", description: "matches the rest of the repo" }, { label: "Tabs", description: nil }]
    entry = E.new(kind: :asked, run: "r-1", step: "build", role: "dev", question: question, waiting: 60,
                  bound_key_id: "k", read_only: false, options: options)
    Wf::Tui::App.new(owner_key_id: "k", state_dir: "/s")
                .update(Wf::Tui::App::Poll.new(entries: [entry], now: NOW)).update(:enter)
  end

  def test_a_reply_with_options_shows_them_the_picker_and_the_note
    [80, 40].each do |width|
      lines = frame(offered, width: width, height: 16).map(&:rstrip)
      assert_equal ["reply  r-1  build  dev", "Tabs or spaces for the config file?",
                    "  Spaces — matches the rest of the repo", "  Tabs", "", "pick:  [Spaces]  Tabs   other", "",
                    "note (optional)", "_"], lines[2, 9], "at #{width} columns"
    end
    assert_equal Wf::Tui::Frame::REPLY_PICK_HELP, frame(offered, width: 80).last.rstrip
  end

  def test_with_other_picked_the_field_is_your_answer
    lines = frame(offered.update(:left), width: 40).map(&:rstrip)
    assert_includes lines, "pick:   Spaces   Tabs  [other]"
    assert_includes lines, "your answer"
    refute_includes lines, "note (optional)"
  end

  def test_a_tap_on_an_option_picks_it
    a = offered
    lines = frame(a, width: 80)
    row = lines.index { |l| l.start_with?("pick:") }
    col = lines[row].index("Tabs")
    tap = Wf::Tui::Frame.tap(a, Struct.new(:row, :col).new(row, col), width: 80, height: 16)
    assert_equal Wf::Tui::App::Choose.new(index: 1), tap
    assert_equal "Tabs", a.update(tap).form.picked
  end

  def test_a_short_screen_cuts_the_question_and_options_and_keeps_the_picker_and_field
    a = offered(question: (1..20).map { |i| "q#{i}" }.join("\n"))
    lines = frame(a, height: 10, width: 80).map(&:rstrip)
    assert_equal 10, lines.size
    assert_includes lines, "[ctrl-o reads all 22 lines]"
    assert(lines.any? { |l| l.start_with?("pick:  [Spaces]") })
    assert_includes lines, "note (optional)"
    assert_includes lines, "_"
    pager = a.update(:open).pager
    assert_equal "q20\n  Spaces — matches the rest of the repo\n  Tabs", pager.text.lines.last(3).join
  end

  def test_a_notice_replaces_the_help_line_on_the_inbox
    entry = E.new(kind: :blocked, run: "r-2", step: "build", reason: "no_ready")
    a = Wf::Tui::App.new(owner_key_id: "k", state_dir: "/s")
                    .update(Wf::Tui::App::Poll.new(entries: [entry], now: NOW)).update(:enter)
    assert_match(/see wf show r-2/, frame(a, width: 80).last)
  end
end
