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

  MESSAGE = "wf: step approve is no longer waiting for that answer in run r-1.\nwf: nothing was recorded."

  def refused(app, message = MESSAGE)
    app.update(:submit).update(Wf::Tui::App::Answered.new(result: Wf::Actions::Answer::Rejected.new(code: 67, message: message)))
  end

  def typed(app, text) = text.chars.reduce(app) { |s, c| s.update(c == "\n" ? :enter : c) }
  def draft(lines = 40) = (1..lines).map { |i| "d#{i}" }.join("\n")

  # Every line of the message, wrapped, on the screen together, and the
  # cursor's line above them.
  def assert_in_view(app, message, cursor, width:, height:)
    lines = frame(app, width: width, height: height).map(&:rstrip)
    wrapped = Wf::Tui::Text.wrap(message, width).map(&:rstrip)
    at = lines.each_cons(wrapped.size).find_index(wrapped)
    assert at, "the message at #{width}x#{height}:\n#{lines.join("\n")}"
    assert_includes lines.first(at), cursor, "the cursor's line at #{width}x#{height}:\n#{lines.join("\n")}"
    lines
  end

  def test_a_refusal_stays_in_view_under_a_draft_of_any_length
    lines = assert_in_view(refused(typed(form, draft)), MESSAGE, "d40_", width: 80, height: 16)
    assert_equal ["answer  r-1  approve", "", "exit:  [approve]  changes ", ""].map(&:rstrip), lines[2, 4]
    assert_equal %w[d35 d36 d37 d38 d39 d40_], lines.grep(/\Ad\d/)
    assert_equal Wf::Tui::Frame::FORM_HELP, lines.last
  end

  def test_and_under_one_long_line
    assert_in_view(refused(typed(form, "#{"x" * 4000}y")), MESSAGE, "y_", width: 40, height: 14)
  end

  def test_and_on_a_small_screen
    long = refused(typed(form(question: "q\n" * 30), draft))
    [[80, 8], [80, 6], [40, 12], [40, 8], [30, 12], [30, 8]].each do |width, height|
      assert_in_view(long, MESSAGE, "d40_", width: width, height: height)
    end
  end

  def test_and_in_the_other_forms
    said = Wf::Tui::App::OTHER_EMPTY
    other = typed(offered.update(:left), "\n" * 30).update(:submit)
    reply = refused(typed(offered, draft))
    start = Wf::Tui::App.new(owner_key_id: "k", state_dir: "/s").update("n")
                        .update(Wf::Tui::App::Workflows.new(names: ["fix"], error: nil, inputs: { "fix" => %w[pr base] }))
    start_text = typed(4.times.reduce(start) { |x, _| x.update(:down) }, draft)
    in_field = start_text.update(:up).update(:up).update(:submit)
    blocked = E.new(kind: :blocked, run: "r-2", step: "build", reason: "no_ready", text: "why\n" * 20)
    dismiss = Wf::Tui::App.new(owner_key_id: "k", state_dir: "/s")
                          .update(Wf::Tui::App::Poll.new(entries: [blocked], now: NOW)).update("d")
    [[80, 10], [40, 10], [30, 9]].each do |width, height|
      assert_in_view(other, said, "_", width: width, height: height)
      assert_in_view(reply, MESSAGE, "d40_", width: width, height: height)
      assert_in_view(start_text.update(:submit), "pr and base are required", "d40_", width: width, height: height)
      assert_in_view(in_field, "pr and base are required", "pr:    _", width: width, height: height)
      assert_in_view(refused(typed(dismiss, draft)), MESSAGE, "d40_", width: width, height: height)
    end
  end

  # With nothing refused too.
  def test_a_long_draft_keeps_the_cursor_in_view
    assert_includes frame(typed(form, draft), width: 80).map(&:rstrip), "d40_"
  end

  # The buttons make way, the last row (esc) last; what is left of them is
  # still where a tap says.
  def test_the_buttons_make_way_for_a_refusal_and_esc_stays
    a = refused(typed(form, draft))
    lines = assert_in_view(a, MESSAGE, "d40_", width: 30, height: 8)
    assert_includes lines.last, "[esc cancel]"
    tap = Wf::Tui::Frame.tap(a, Struct.new(:row, :col).new(7, lines.last.index("esc")), width: 30, height: 8)
    assert_equal :escape, tap
  end

  def test_a_tap_still_finds_the_picker_under_a_refusal
    a = refused(typed(form, draft))
    [16, 9].each do |height|
      lines = frame(a, width: 80, height: height)
      row = lines.index { |l| l.start_with?("exit:") }
      tap = Wf::Tui::Frame.tap(a, Struct.new(:row, :col).new(row, lines[row].index("changes")), width: 80, height: height)
      assert_equal Wf::Tui::App::Choose.new(index: 1), tap
    end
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
