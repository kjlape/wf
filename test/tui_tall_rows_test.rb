# frozen_string_literal: true

require "test_helper"
require "wf/tui"

# On a narrow screen (a phone) each inbox and runs-list entry is a first
# line, a detail line and a gap, so a fingertip can hit it. A tap on an
# entry selects it; a tap on the selected entry opens it.
class TuiTallRowsTest < Minitest::Test
  E = Wf::Views::Inbox::Entry
  F = Wf::Tui::Frame
  Tap = Wf::Tui::Input::Tap
  NOW = Time.utc(2026, 11, 17, 12, 0, 0)

  def waiting(run) = E.new(kind: :waiting, run: run, step: "approve", question: "Merge it?\nmore\n",
                           exits: %w[approve changes], waiting: 240, bound_key_id: "k", read_only: false)

  def blocked(run) = E.new(kind: :blocked, run: run, step: "deliver", reason: "exit_escalate", text: "gate failed\n")
  def stale(run) = E.new(kind: :stale, run: run, step: "build", last_event_at: (NOW - 7200).iso8601)

  def app(entries)
    Wf::Tui::App.new(owner_key_id: "k", state_dir: "/s").update(Wf::Tui::App::Poll.new(entries: entries, now: NOW))
  end

  def frame(a, width: 40, height: 20) = F.build(a, width: width, height: height).map(&:rstrip)
  def tap(a, row, col = 5, width: 40, height: 20) = F.tap(a, Tap.new(row: row, col: col), width: width, height: height)

  def test_a_narrow_inbox_entry_is_a_first_line_a_detail_line_and_a_gap
    lines = frame(app([waiting("r-1"), blocked("r-2"), stale("r-3")]))
    assert_equal ["> waiting  r-1  approve  (4m)", "    Merge it?…", "",
                  "  blocked  r-2  deliver  exit_escalate", "    gate failed", "",
                  "  stale    r-3  build", "    last event 2h ago (no runner; wf res", ""], lines[2, 9]
  end

  def test_a_wide_inbox_stays_one_row_per_entry
    lines = frame(app([waiting("r-1"), blocked("r-2")]), width: 80)
    assert_equal "> waiting  r-1  approve  (4m)  Merge it?…", lines[2]
    assert_equal "  blocked  r-2  deliver  exit_escalate  gate failed", lines[3]
  end

  def test_the_narrow_inbox_scrolls_whole_entries_into_view
    a = app((1..6).map { |i| waiting("r-#{i}") })
    a = 5.times.reduce(a) { |x, _| x.update(:down) }
    lines = frame(a, height: 10)
    assert_includes lines, "> waiting  r-6  approve  (4m)"
    assert_includes lines, "    Merge it?…"
  end

  def test_a_tap_on_any_row_of_an_entry_selects_it
    a = app([waiting("r-1"), blocked("r-2")])
    [5, 6, 7].each do |row|
      picked = a.update(tap(a, row))
      assert_equal "r-2", picked.selected_run
      assert_equal :inbox, picked.mode
    end
  end

  def test_a_tap_on_the_selected_entry_opens_it
    a = app([waiting("r-1"), blocked("r-2")])
    opened = a.update(tap(a, 3))
    assert_equal :form, opened.mode
    assert_equal "r-1", opened.form.run
  end

  def test_a_tap_below_the_entries_or_on_the_header_is_nothing
    a = app([waiting("r-1")])
    assert_nil tap(a, 0)
    assert_nil tap(a, 1)
    assert_nil tap(a, 10)
  end

  def test_a_tap_follows_the_scroll
    a = app((1..6).map { |i| waiting("r-#{i}") })
    a = 5.times.reduce(a) { |x, _| x.update(:down) }
    lines = frame(a, height: 10)
    row = lines.index("  waiting  r-5  approve  (4m)")
    assert_equal "r-5", a.update(tap(a, row, height: 10)).selected_run
  end

  def test_taps_select_on_a_wide_screen_too
    a = app([waiting("r-1"), blocked("r-2")])
    assert_equal "r-2", a.update(tap(a, 3, width: 80)).selected_run
  end

  def test_a_tap_on_an_entry_clears_a_notice
    a = app([waiting("r-1"), blocked("r-2")]).with(notice: "done")
    picked = a.update(tap(a, 5))
    assert_nil picked.notice
    assert_equal "r-2", picked.selected_run
  end

  Row = Wf::Views::Runs::Row

  def runs_app
    rows = [Row.new(run: "r-2", workflow: "cycle", state: :running, step: "build", age: 60),
            Row.new(run: "r-1", workflow: "deliver", state: :done, step: nil, age: 7200)]
    app([]).update("r").update(Wf::Tui::App::Poll.new(entries: [], now: NOW, runs: rows))
  end

  def test_a_narrow_runs_list_entry_is_a_first_line_a_detail_line_and_a_gap
    lines = frame(runs_app)
    assert_equal ["runs", "> r-2  cycle", "    running  build  1m ago", "",
                  "  r-1  deliver", "    done  2h ago", ""], lines[2, 7]
  end

  def test_a_tap_on_a_run_selects_it_and_a_second_tap_views_it
    a = runs_app
    a = a.update(tap(a, 6))
    assert_equal "r-1", a.runs_selected
    a = a.update(tap(a, 7))
    assert_equal :run, a.mode
    assert_equal "r-1", a.viewing
  end

  def test_a_tap_on_the_runs_title_is_nothing
    assert_nil tap(runs_app, 2)
  end
end

# On the answer and start forms, a tap on an exit (or a workflow) picks it.
class TuiTapExitsTest < Minitest::Test
  F = Wf::Tui::Frame
  Tap = Wf::Tui::Input::Tap

  def form_app(kind: :answer, exits: %w[approve changes reject])
    form = Wf::Tui::App::Form.new(run: "r-1", step: "s", question: "ok?", exits: exits, kind: kind)
    Wf::Tui::App.new(owner_key_id: "k", state_dir: "/s").with(mode: :form, form: form, text: "hi")
  end

  def lines(a) = F.build(a, width: 40, height: 20).map(&:rstrip)
  def tap(a, row, col) = F.tap(a, Tap.new(row: row, col: col), width: 40, height: 20)

  def test_a_tap_on_an_exit_picks_it_and_keeps_the_text
    a = form_app
    row = lines(a).index { |l| l.start_with?("exit:") }
    picked = a.update(tap(a, row, lines(a)[row].index("reject")))
    assert_equal "reject", picked.form.exit
    assert_equal "hi", picked.text
    assert_equal "exit:   approve   changes  [reject]", lines(picked)[row]
  end

  def test_the_gap_after_an_exit_belongs_to_it
    a = form_app
    row = lines(a).index { |l| l.start_with?("exit:") }
    assert_equal "changes", a.update(tap(a, row, lines(a)[row].index("changes") - 1)).form.exit
    assert_equal "approve", a.update(tap(a, row, lines(a)[row].index(" changes") - 1)).form.exit
  end

  def test_a_tap_on_the_label_or_the_question_is_nothing
    a = form_app
    row = lines(a).index { |l| l.start_with?("exit:") }
    assert_nil tap(a, row, 0)
    assert_nil tap(a, 3, 1)
  end

  def test_a_tap_on_a_workflow_picks_it_on_the_start_form
    a = form_app(kind: :start, exits: %w[cycle deliver])
    row = lines(a).index { |l| l.start_with?("workflow:") }
    assert_equal "deliver", a.update(tap(a, row, lines(a)[row].index("deliver"))).form.exit
  end
end
