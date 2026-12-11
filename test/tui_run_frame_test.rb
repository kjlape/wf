# frozen_string_literal: true

require "test_helper"
require "wf/tui"

# Wf::Tui::Frame.build for the run view and the runs list.
class TuiRunFrameTest < Minitest::Test
  App = Wf::Tui::App
  E = Wf::Views::Inbox::Entry
  V = Wf::Views::Run
  NOW = Time.utc(2026, 11, 17, 12, 0, 0)
  REF = "c0ffee" + ("0" * 58)

  def view(steps: 2)
    rows = [V::Step.new(step: "build", by: "dev", trigger: "start", outcome: "done", duration: 240, ref: REF),
            V::Step.new(step: "verify", by: "script tests", trigger: "done", outcome: "open", duration: 3)]
    rows += (3..steps).map { |i| V::Step.new(step: "s#{i}", by: "dev", trigger: "done", outcome: "done", duration: 1) }
    V::View.new(header: V::Header.new(run: "r-1", workflow: "fix", state: :running, step: "verify", turns: 2,
                                      worktree: { path: "/w/r-1", branch: "wf/r-1", base: "main", head: "abcdef1234567890" }),
                steps: rows,
                sessions: [V::Session.new(role: "dev", mux: "herdr", window: "t1", pane: "p1", status: "idle")],
                anomalies: [],
                tail: [V::Event.new(seq: 7, age: 3, type: "step.entered", author: "runner", summary: "to=verify")])
  end

  def app(v = view)
    entry = E.new(kind: :blocked, run: "r-1", step: "verify", reason: "no_ready")
    App.new(owner_key_id: "k", state_dir: "/s").update(App::Poll.new(entries: [entry], now: NOW)).update("v")
       .update(App::Poll.new(entries: [entry], now: NOW, view: v))
  end

  def frame(app, width: 80, height: 24) = Wf::Tui::Frame.build(app, width: width, height: height)

  def assert_shape(lines, width, height)
    assert_equal height, lines.size
    lines.each { |l| assert_equal width, l.length, l.inspect }
  end

  def test_the_header_step_rows_sessions_and_tail
    lines = frame(app).map(&:rstrip)
    assert_includes lines, "run:      r-1 (workflow fix)"
    assert_includes lines, "state:    running"
    assert_includes lines, "worktree: /w/r-1 (wf/r-1 from main at abcdef123456)"
    assert_includes lines, "> build   dev           start  done  4m  c0ffee000000"
    assert_includes lines, "  verify  script tests  done   open  3s  -"
    assert_includes lines, "  dev  herdr  window t1  pane p1  idle"
    assert_includes lines, "  #7  3s  step.entered  runner  to=verify"
    assert_equal Wf::Tui::Frame::RUN_HELP, lines.last
  end

  def test_the_selection_moves_with_the_row
    lines = frame(app.update(:down)).map(&:rstrip)
    assert_includes lines, "  build   dev           start  done  4m  c0ffee000000"
    assert_includes lines, "> verify  script tests  done   open  3s  -"
  end

  def test_before_the_first_poll_it_says_loading
    a = App.new(owner_key_id: "k", state_dir: "/s")
           .update(App::Poll.new(entries: [E.new(kind: :blocked, run: "r-1", step: "b", reason: "x")], now: NOW)).update("v")
    assert_includes frame(a).map(&:rstrip), "loading r-1…"
  end

  def test_lines_are_exactly_width_wide
    assert_shape frame(app, width: 30, height: 12), 30, 12
    assert_shape frame(app, width: 0, height: 0), 0, 0
    assert_shape frame(app, width: 3, height: 2), 3, 2
  end

  def test_many_steps_scroll_to_keep_the_selection_and_the_header_visible
    a = app(view(steps: 40))
    39.times { a = a.update(:down) }
    lines = frame(a, height: 16).map(&:rstrip)
    assert_includes lines, "run:      r-1 (workflow fix)"
    assert(lines.any? { |l| l.start_with?("> s40") }, lines.join("\n"))
  end

  def test_the_pager_lines_are_exactly_width_wide
    a = app.update(:enter).update(App::Loaded.new(ref: REF, text: "#{"y" * 100}\n\tTabbed\e[31m\n"))
    assert_shape frame(a, width: 30, height: 10), 30, 10
    assert_equal Wf::Tui::Frame::PAGER_HELP, frame(a).last.rstrip
  end

  def test_the_runs_list
    rows = [Wf::Views::Runs::Row.new(run: "r-2", workflow: "fix", state: :blocked, step: "build", age: 120),
            Wf::Views::Runs::Row.new(run: "r-1", workflow: "gated", state: :running, step: "approve", age: 7200)]
    a = App.new(owner_key_id: "k", state_dir: "/s").update(App::Poll.new(entries: [], now: NOW)).update("r")
           .update(App::Poll.new(entries: [], now: NOW, runs: rows)).update(:down)
    lines = frame(a).map(&:rstrip)
    assert_includes lines, "runs"
    assert_includes lines, "  r-2  fix    blocked  build    2m ago"
    assert_includes lines, "> r-1  gated  running  approve  2h ago"
    assert_equal Wf::Tui::Frame::RUNS_HELP, lines.last
    assert_shape frame(a, width: 20, height: 5), 20, 5
  end

  def test_an_empty_runs_list
    a = App.new(owner_key_id: "k", state_dir: "/s").update(App::Poll.new(entries: [], now: NOW)).update("r")
           .update(App::Poll.new(entries: [], now: NOW, runs: []))
    assert_includes frame(a).map(&:rstrip), "  no runs yet"
  end

  def test_the_runs_list_tags_a_run_held_by_a_terminal_wide_and_narrow
    rows = [Wf::Views::Runs::Row.new(run: "r-2", workflow: "fix", state: :running, step: "build", age: 120, terminal: true),
            Wf::Views::Runs::Row.new(run: "r-1", workflow: "gated", state: :running, step: "approve", age: 7200,
                                     terminal: false)]
    a = App.new(owner_key_id: "k", state_dir: "/s").update(App::Poll.new(entries: [], now: NOW)).update("r")
           .update(App::Poll.new(entries: [], now: NOW, runs: rows))
    lines = frame(a).map(&:rstrip)
    assert_includes lines, "> r-2  fix    running  build    2m ago  [in a terminal]"
    assert_includes lines, "  r-1  gated  running  approve  2h ago"
    narrow = frame(a, width: 50).map(&:rstrip)
    assert_equal ["runs", "> r-2  fix", "    running  build  2m ago  [in a terminal]", "",
                  "  r-1  gated", "    running  approve  2h ago"], narrow[2, 6]
  end

  def test_the_run_header_tags_a_run_held_by_a_terminal
    v = view
    v.header.terminal = true
    assert_includes frame(app(v)).map(&:rstrip), "state:    running  [in a terminal]"
  end
end
