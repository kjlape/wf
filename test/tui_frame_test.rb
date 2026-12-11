# frozen_string_literal: true

require "test_helper"
require "wf/tui"

# Wf::Tui::Frame.build: the screen as exactly height lines of width chars.
class TuiFrameTest < Minitest::Test
  include WfTestHelpers

  E = Wf::Views::Inbox::Entry
  NOW = Time.utc(2026, 11, 17, 12, 0, 0)

  def waiting(run, read_only: false, question: "Merge it, or send it back with changes?\n")
    E.new(kind: :waiting, run: run, step: "approve", question: question, exits: %w[approve changes],
          waiting: 240, bound_key_id: "k", read_only: read_only)
  end

  def blocked(run) = E.new(kind: :blocked, run: run, step: "deliver", reason: "exit_escalate", text: "gate failed\nmore\n")
  def stale(run) = E.new(kind: :stale, run: run, step: "build", last_event_at: (NOW - 7200).iso8601)

  def app(entries, error: nil)
    Wf::Tui::App.new(owner_key_id: "abc123", state_dir: "/home/me/.wf")
                .update(Wf::Tui::App::Poll.new(entries: entries, now: NOW, error: error))
  end

  def frame(app, width: 80, height: 10) = Wf::Tui::Frame.build(app, width: width, height: height)

  def assert_shape(lines, width, height)
    assert_equal height, lines.size
    lines.each { |l| assert_equal width, l.length, l.inspect }
  end

  def test_the_header_names_the_owner_key_and_the_state_directory
    assert_equal "wf  owner abc123  /home/me/.wf", frame(app([])).first.rstrip
  end

  def test_the_header_counts_the_live_runs
    live = Wf::Tui::App.new(owner_key_id: "abc123", state_dir: "/home/me/.wf")
                       .update(Wf::Tui::App::Poll.new(entries: [], now: NOW, live: 2))
    assert_equal "wf  owner abc123  /home/me/.wf  live 2", frame(live).first.rstrip
    none = live.update(Wf::Tui::App::Poll.new(entries: [], now: NOW, live: 0))
    assert_equal "wf  owner abc123  /home/me/.wf", frame(none).first.rstrip
  end

  def test_one_row_of_each_kind_with_the_selection_marked
    lines = frame(app([waiting("r-1"), blocked("r-2"), stale("r-3")])).map(&:rstrip)
    assert_includes lines, "> waiting  r-1  approve  (4m)  Merge it, or send it back with changes?"
    assert_includes lines, "  blocked  r-2  deliver  exit_escalate  gate failed…"
    assert_includes lines, "  stale    r-3  build  last event 2h ago (no runner; wf resume r-3)"
  end

  def test_a_read_only_entry_is_marked
    lines = frame(app([waiting("r-1", read_only: true)]), width: 100).map(&:rstrip)
    assert_includes lines, "> waiting  r-1  approve  (4m)  [read-only]  Merge it, or send it back with changes?"
  end

  def test_the_empty_inbox
    lines = frame(app([]))
    assert_shape lines, 80, 10
    assert_includes lines.map(&:rstrip), "  nothing needs you"
  end

  def test_the_last_line_says_how_to_move_and_quit
    assert_equal Wf::Tui::Frame::HELP, frame(app([])).last.rstrip
  end

  def test_an_error_replaces_the_help_line
    assert_equal "error: boom", frame(app([], error: "boom")).last.rstrip
  end

  def test_lines_are_exactly_width_wide_and_height_tall
    lines = frame(app([waiting("r-1", question: "#{"x" * 200}\n"), blocked("r-2")]), width: 40, height: 7)
    assert_shape lines, 40, 7
    assert lines[2].start_with?("> waiting  r-1  approve  (4m)")
    assert lines[3].start_with?("    xxxx")
  end

  def test_a_tiny_screen_is_still_exactly_its_size
    assert_shape frame(app([waiting("r-1")]), width: 5, height: 2), 5, 2
    assert_shape frame(app([waiting("r-1")]), width: 0, height: 0), 0, 0
  end

  def test_the_list_scrolls_to_keep_the_selection_visible
    a = app((1..10).map { |i| blocked("r-#{i}") })
    9.times { a = a.update(:down) }
    lines = frame(a, height: 6).map(&:rstrip)
    assert_shape frame(a, height: 6), 80, 6
    assert(lines.any? { |l| l.start_with?("> blocked  r-10") })
  end
  # Cycle daemon 02: a paused entry (D4) draws as a stale one does.
  def paused(run, not_resumed: nil)
    E.new(kind: :paused, run: run, step: "review", paused_at: "2026-12-04T08:58:00Z", why: "maintenance",
          not_resumed: not_resumed)
  end

  def test_a_paused_entry_says_when_and_why_at_80_and_40_columns
    in_utc do
      lines = frame(app([paused("r-5be1")])).map(&:rstrip)
      assert_includes lines, "> paused   r-5be1  review  2026-12-04 08:58 by the owner (maintenance)"
      narrow = frame(app([paused("r-5be1")]), width: 40, height: 7)
      assert_shape narrow, 40, 7
      assert_equal "> paused   r-5be1  review", narrow[2].rstrip
      assert narrow[3].start_with?("    2026-12-04 08:58 by the owner"), narrow[3]
    end
  end

  def test_a_paused_entry_not_resumed_says_why
    in_utc do
      lines = frame(app([paused("r-5be1", not_resumed: "the workflow changed")]), width: 120).map(&:rstrip)
      assert_includes lines,
                      "> paused   r-5be1  review  2026-12-04 08:58 by the owner (maintenance); not resumed: the workflow changed"
    end
  end

  def test_a_waiting_entry_held_by_a_terminal_is_tagged_on_a_wide_and_a_narrow_row
    entry = waiting("r-1", read_only: true).tap { |e| e.terminal = true }
    lines = frame(app([entry]), width: 120).map(&:rstrip)
    assert_includes lines,
                    "> waiting  r-1  approve  (4m)  [read-only]  [in a terminal]  Merge it, or send it back with changes?"
    narrow = frame(app([entry]), width: 50).map(&:rstrip)
    assert_equal "> waiting  r-1  approve  (4m)  [read-only]", narrow[2]
    assert narrow[3].start_with?("    [in a terminal]  Merge it,"), narrow[3]
  end

  def test_an_asked_entry_held_by_a_terminal_is_tagged
    entry = E.new(kind: :asked, run: "r-1", step: "build", role: "dev", question: "Tabs?\n", waiting: 60,
                  bound_key_id: "k", read_only: false, terminal: true)
    assert_includes frame(app([entry])).map(&:rstrip), "> asked    r-1  build  dev (1m)  [in a terminal]  Tabs?"
  end
end
