# frozen_string_literal: true

require "test_helper"
require "wf/tui"

# Wf::Tui::App: the TUI's state and update(event), gem-free.
class TuiAppTest < Minitest::Test
  E = Wf::Views::Inbox::Entry
  NOW = Time.utc(2026, 11, 17, 12, 0, 0)

  def entries(*runs) = runs.map { |r| E.new(kind: :blocked, run: r, step: "build", reason: "no_ready") }
  def app = Wf::Tui::App.new(owner_key_id: "k", state_dir: "/s")
  def poll(entries, now: NOW) = Wf::Tui::App::Poll.new(entries: entries, now: now)

  def test_starts_on_the_inbox_with_nothing_selected
    a = app
    assert_equal :inbox, a.mode
    assert_equal "", a.text
    assert_nil a.selected
    refute a.quit?
  end

  def test_a_poll_selects_the_first_entry
    a = app.update(poll(entries("r-1", "r-2")))
    assert_equal 0, a.selected
    assert_equal "r-1", a.selected_run
    assert_equal NOW, a.now
  end

  def test_up_and_down_move_the_selection_and_stop_at_the_ends
    a = app.update(poll(entries("r-1", "r-2", "r-3")))
    a = a.update(:down).update(:down).update(:down)
    assert_equal "r-3", a.selected_run
    a = a.update(:up).update(:up).update(:up)
    assert_equal "r-1", a.selected_run
  end

  def test_update_returns_a_new_state
    a = app.update(poll(entries("r-1", "r-2")))
    b = a.update(:down)
    assert_equal "r-1", a.selected_run
    assert_equal "r-2", b.selected_run
  end

  def test_a_poll_keeps_the_selection_on_the_same_run
    a = app.update(poll(entries("r-1", "r-2"))).update(:down)
    a = a.update(poll(entries("r-0", "r-1", "r-2")))
    assert_equal "r-2", a.selected_run
    assert_equal 2, a.selected
  end

  def test_a_vanished_run_moves_the_selection_to_the_next_entry
    a = app.update(poll(entries("r-1", "r-2", "r-3"))).update(:down)
    a = a.update(poll(entries("r-1", "r-3")))
    assert_equal "r-3", a.selected_run
  end

  def test_a_vanished_last_run_moves_the_selection_to_the_new_last_entry
    a = app.update(poll(entries("r-1", "r-2", "r-3"))).update(:down).update(:down)
    a = a.update(poll(entries("r-0", "r-1", "r-2")))
    assert_equal "r-2", a.selected_run
  end

  def test_an_empty_inbox_selects_nothing_and_keys_do_not_crash
    a = app.update(poll(entries("r-1"))).update(poll([]))
    assert_nil a.selected
    assert_nil a.update(:down).update(:up).update(:enter).selected
  end

  def test_quit
    assert app.update(:quit).quit?
  end

  def test_a_failed_poll_keeps_the_entries_and_records_the_error
    a = app.update(poll(entries("r-1")))
    a = a.update(Wf::Tui::App::Poll.new(entries: nil, now: NOW, error: "boom"))
    assert_equal "r-1", a.selected_run
    assert_equal "boom", a.error
    assert_nil a.update(poll(entries("r-1"))).error
  end

  def test_unknown_events_change_nothing
    a = app.update(poll(entries("r-1")))
    assert_equal a, a.update(:nonsense)
  end
end
