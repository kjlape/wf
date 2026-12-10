# frozen_string_literal: true

require "test_helper"
require "wf/tui"

# Cycle detach 10: D on a run a terminal holds (09's [in a terminal]) asks
# first, and y asks the loop to run `wf detach <run>`, whose output comes
# back as the notice. Rows without the marker don't offer it. App is pure.
class TuiDetachTest < Minitest::Test
  App = Wf::Tui::App
  E = Wf::Views::Inbox::Entry
  V = Wf::Views::Run
  R = Wf::Views::Runs::Row
  NOW = Time.utc(2026, 11, 17, 12, 0, 0)

  def waiting(run, terminal:)
    E.new(kind: :waiting, run: run, step: "approve", question: "Ship it?", exits: %w[done], waiting: 60,
          bound_key_id: "k", read_only: false, terminal: terminal)
  end

  def inbox(terminal: true)
    App.new(owner_key_id: "k", state_dir: "/s").update(App::Poll.new(entries: [waiting("r-c41a", terminal: terminal)],
                                                                     now: NOW))
  end

  def runs(terminal: true)
    rows = [R.new(run: "r-c41a", workflow: "fix", state: :running, step: "build", age: 60, terminal: terminal)]
    inbox.update("r").update(App::Poll.new(entries: inbox.entries, now: NOW, runs: rows))
  end

  def run_screen(terminal: true)
    header = V::Header.new(run: "r-c41a", workflow: "fix", state: :running, step: "build", turns: 1, terminal: terminal)
    view = V::View.new(header: header, steps: [], sessions: [], anomalies: [], tail: [])
    inbox.update("v").update(App::Poll.new(entries: inbox.entries, now: NOW, view: view))
  end

  def frame(app) = Wf::Tui::Frame.build(app, width: 80, height: 12).map(&:rstrip)

  def test_d_on_a_marked_inbox_row_asks_first
    a = inbox.update("D")
    assert_equal App::ConfirmDetach.new(run: "r-c41a"), a.confirm
    assert_nil a.detach
    assert_equal ["detach r-c41a to the daemon? (y/n)", "[y detach] [n cancel]"], frame(a).last(2)
  end

  def test_d_on_a_marked_runs_row_and_run_screen_asks_too
    assert_equal App::ConfirmDetach.new(run: "r-c41a"), runs.update("D").confirm
    assert_equal App::ConfirmDetach.new(run: "r-c41a"), run_screen.update("D").confirm
  end

  def test_y_asks_the_loop_to_detach_and_the_result_is_a_notice
    a = inbox.update("D").update("y")
    assert_nil a.confirm
    assert_equal App::Detach.new(run: "r-c41a"), a.detach
    assert_nil a.resume

    done = a.update(App::Detached.new(text: "wf: r-c41a is now in the daemon (notes, fix, at approve)"))
    assert_nil done.detach
    assert_equal "wf: r-c41a is now in the daemon (notes, fix, at approve)", done.notice
  end

  def test_n_and_esc_cancel
    asked = inbox.update("D")
    [asked.update("n"), asked.update(:escape)].each do |a|
      assert_nil a.confirm
      assert_nil a.detach
    end
  end

  def test_unmarked_rows_do_not_offer_it
    [inbox(terminal: false), runs(terminal: false), run_screen(terminal: false)].each do |a|
      after = a.update("D")
      assert_nil after.confirm
      assert_nil after.detach
      refute_includes frame(a).last, "D detach"
    end
  end

  def test_the_bars_of_marked_rows_name_d
    assert_equal "[up] [down] [enter answer] [D detach] [v run] [r runs] [n new run] [S stop] [q quit]",
                 Wf::Tui::Buttons.text(Wf::Tui::Buttons::INBOX_TERMINAL)
    assert_includes frame(inbox).last(2).join(" "), "[D detach]"
    assert_includes frame(runs).last(2).join(" "), "[D detach]"
    assert_includes frame(run_screen).last(2).join(" "), "[D detach]"
  end

  class Recorder
    attr_reader :frames

    def initialize = @frames = []
    def size = [10, 80]
    def open = nil
    def close = nil
    def paint(lines) = @frames << lines
  end

  # The loop: D, then y, on a live run the daemon doesn't hold hands the run
  # to detach (the CLI's `wf detach <run>`), and its line is the notice.
  def test_the_loop_runs_detach_and_shows_its_line
    Dir.mktmpdir do |dir|
      clock = Wf::FakeClock.new
      store = Wf::Store.new(File.join(dir, ".wf"), clock: clock)
      store.append("r-1", type: "workflow.bound", author: "runner", payload: { "workflow" => "fix" })
      store.append("r-1", type: "run.started", author: "runner", payload: {})
      store.append("r-1", type: "step.entered", author: "runner", payload: { "to" => "build", "trigger" => "start" })
      r, w = IO.pipe
      w.write("rDy")
      w.close
      painter = Recorder.new
      asked = []
      store.hold_run("r-1") do
        Wf::Tui.run(store: store, owner_key_id: "k", input: Wf::Tui::Input.new(r), painter: painter, clock: clock,
                    daemon: -> { App::Machine.new(held: Set.new) },
                    detach: ->(run) { asked << run && "wf: #{run} is now in the daemon (fix, at build)" })
      end
      r.close
      assert_equal ["r-1"], asked
      assert(painter.frames.any? { |f| f.last.rstrip == "wf: r-1 is now in the daemon (fix, at build)" })
    end
  end

  def test_without_detach_the_loop_says_it_cannot
    assert_equal "wf: cannot detach runs here", Wf::Tui.detach_notice(nil, "r-1")
  end
end
