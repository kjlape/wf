# frozen_string_literal: true

require "test_helper"
require "wf/tui"

# Cycle daemon 13: in the TUI a paused run resumes on Enter-y, S stops every
# run (after a why), and the top line says a stop is under way or the daemon
# runs another wf.
class TuiPauseTest < Minitest::Test
  include WfTestHelpers

  E = Wf::Views::Inbox::Entry
  F = Wf::Tui::Frame
  NOW = Time.utc(2026, 12, 4, 9, 30, 0)

  def paused(run = "r-5be1", why: "maintenance")
    E.new(kind: :paused, run: run, step: "review", paused_at: "2026-12-04T08:58:00Z", why: why)
  end

  def app(entries = [paused], machine: nil, **poll)
    Wf::Tui::App.new(owner_key_id: "k1", state_dir: "/state/wf")
                .update(Wf::Tui::App::Poll.new(entries: entries, now: NOW, machine: machine, **poll))
  end

  def machine(**kw) = Wf::Tui::App::Machine.new(**kw)
  def frame(a, width: 80, height: 10) = F.build(a, width: width, height: height)
  def type(a, text) = text.chars.reduce(a) { |x, c| x.update(c) }

  # Paused entries

  def test_enter_on_a_paused_entry_asks_when_and_why
    in_utc do
      a = app.update(:enter)
      assert a.confirm
      lines = frame(a).map(&:rstrip)
      assert_equal "resume r-5be1? (paused 2026-12-04 08:58 by the owner, maintenance)", lines[-2]
      assert_equal "[y resume] [n cancel]", lines[-1]
    end
  end

  def test_without_a_why_the_question_leaves_it_out
    in_utc do
      lines = frame(app([paused(why: nil)]).update(:enter)).map(&:rstrip)
      assert_equal "resume r-5be1? (paused 2026-12-04 08:58 by the owner)", lines[-2]
    end
  end

  def test_y_asks_the_loop_to_resume_the_paused_run_and_n_cancels
    a = app.update(:enter).update("y")
    assert_nil a.confirm
    assert_equal Wf::Tui::App::Resume.new(run: "r-5be1", paused: true), a.resume
    assert_nil app.update(:enter).update("n").resume
    assert_nil app.update(:enter).update("n").confirm
  end

  def test_a_stale_resume_is_not_a_paused_one
    stale = E.new(kind: :stale, run: "r-3", step: "build", last_event_at: "2026-12-04T09:00:00Z")
    assert_equal Wf::Tui::App::Resume.new(run: "r-3", paused: false), app([stale]).update(:enter).update("y").resume
  end

  def test_the_bar_for_a_paused_entry_resumes
    assert_equal F::PAUSED_HELP, frame(app).last.rstrip
    assert_includes F::PAUSED_HELP, "[enter resume]"
    assert_includes F::PAUSED_HELP, "[v run]"
  end

  # S

  def test_the_inbox_bar_has_s_stop
    assert_includes F::HELP, "[S stop]"
    assert_includes F::PAUSED_HELP, "[S stop]"
    assert_operator F::HELP.length, :<=, 80
  end

  def test_s_opens_the_stop_form_and_esc_cancels
    a = app.update("S")
    assert_equal :form, a.mode
    assert_equal :stop, a.form.kind
    lines = frame(a).map(&:rstrip)
    assert_equal "stop: pause every run; why?", lines[2]
    assert_equal F::STOP_HELP, lines.last
    back = a.update(:escape)
    assert_equal :inbox, back.mode
    assert_nil back.stop
  end

  def test_enter_submits_the_why_and_asks_the_loop_to_stop
    a = type(app.update("S"), "kernel update").update(:enter)
    assert_equal Wf::Tui::App::Stop.new(why: "kernel update"), a.stop
    assert_equal :inbox, a.mode
    assert_nil a.form
    done = a.update(Wf::Tui::App::Stopped.new(text: "stopping (kernel update)"))
    assert_nil done.stop
    assert_equal "stopping (kernel update)", done.notice
  end

  def test_an_empty_why_stops_without_one
    assert_equal Wf::Tui::App::Stop.new(why: nil), app.update("S").update(:enter).stop
  end

  def test_s_while_stopping_says_so
    a = app(machine: machine(stopping: true, why: "reboot", to_pause: 2)).update("S")
    assert_equal :inbox, a.mode
    assert_equal "already stopping (reboot)", a.notice
  end

  # The top line

  def test_the_top_line_counts_the_runs_to_pause_in_place_of_live
    a = app(machine: machine(stopping: true, why: "kernel update", to_pause: 2), live: 3)
    top = frame(a).first.rstrip
    assert top.end_with?("  stopping (kernel update): 2 to pause"), top
    refute_includes top, "live 3"
    narrow = frame(a, width: 40).first
    assert_equal 40, narrow.length
    assert narrow.end_with?("stopping (kernel update): 2 to pause"), narrow
  end

  def test_a_stop_without_a_why
    top = frame(app(machine: machine(stopping: true, to_pause: 1))).first.rstrip
    assert top.end_with?("  stopping: 1 to pause"), top
  end

  def test_the_top_line_says_the_daemon_runs_another_wf
    a = app(machine: machine(version: "0.3.0"), live: 1)
    top = frame(a).first.rstrip
    assert top.end_with?("  daemon wf 0.3.0: wf daemon restart  live 1"), top
    narrow = frame(a, width: 40).first
    assert narrow.end_with?("daemon wf 0.3.0: wf daemon restart"), narrow
  end

  def test_the_daemon_note_sits_among_the_others
    a = app(machine: machine(version: "0.3.0"), outdated: true, untrusted: "abc")
    top = frame(a, width: 200).first.rstrip
    assert top.end_with?("#{F::OUTDATED}  daemon wf 0.3.0: wf daemon restart  #{F::UNTRUSTED}"), top
  end

  def test_no_machine_note_without_a_stop_or_a_mismatch
    top = frame(app(machine: machine, live: 2)).first.rstrip
    assert top.end_with?("  live 2"), top
  end

  # The loop

  class Recorder
    attr_reader :frames

    def initialize = @frames = []
    def size = [10, 100]
    def open = nil
    def close = nil
    def paint(lines) = @frames << lines.map(&:rstrip)
  end

  # Runs the loop over keys on a store with entries (a paused run's log).
  def loop_with(keys, **lambdas)
    with_tmp do |dir|
      clock = Wf::FakeClock.new
      store = Wf::Store.new(File.join(dir, ".wf"), clock: clock)
      yield store if block_given?
      r, w = IO.pipe
      w.write(keys)
      w.close
      painter = Recorder.new
      Wf::Tui.run(store: store, owner_key_id: "k", input: Wf::Tui::Input.new(r), painter: painter, clock: clock,
                  **lambdas)
      r.close
      painter.frames
    end
  end

  def test_the_loop_stops_once_with_the_why_and_shows_the_notice
    asked = []
    frames = loop_with("Skernel update\r", stop: lambda { |why|
      asked << why
      "stopping (kernel update): every run pauses at its next step"
    })
    assert_equal ["kernel update"], asked
    assert(frames.any? { |f| f.last == "stopping (kernel update): every run pauses at its next step" })
  end

  def test_the_loop_asks_the_daemon_on_every_poll_for_the_top_line
    calls = 0
    daemon = lambda do
      calls += 1
      Wf::Tui::App::Machine.new(stopping: true, why: "kernel update", to_pause: 2)
    end
    frames = loop_with("", daemon: daemon)
    assert_operator calls, :>=, 1
    assert frames.last.first.end_with?("stopping (kernel update): 2 to pause"), frames.last.first
  end

  def test_y_on_a_paused_run_goes_to_the_paused_resume_not_the_tab
    resumed = []
    tab = []
    frames = loop_with("\ry", paused: lambda { |run|
      resumed << run
      Wf::Tui::StartRun::ResumeOk.new(run: run, tab: nil)
    }, resume: ->(run) { tab << run }) do |store|
      store.append("r-5be1", type: "workflow.bound", author: "runner", payload: { "workflow" => "fix" })
      store.append("r-5be1", type: "run.started", author: "runner", payload: {})
      store.append("r-5be1", type: "run.paused", author: "runner",
                             payload: { "by" => "owner", "why" => "maintenance", "stop" => "s-1", "waiting" => nil })
    end
    assert_equal ["r-5be1"], resumed
    assert_empty tab
    assert(frames.any? { |f| f.last == "resuming r-5be1 in the daemon" })
  end

  def test_without_a_paused_resume_the_loop_says_it_cannot
    assert_equal "wf: cannot resume runs here", Wf::Tui.resume_notice(nil, "r-1")
  end

  # Detach cycle 09: the daemon's held runs, from the same poll, mark the
  # runs a terminal holds.
  def runs_list_holding(held)
    with_tmp do |dir|
      clock = Wf::FakeClock.new
      store = Wf::Store.new(File.join(dir, ".wf"), clock: clock)
      store.append("r-1", type: "workflow.bound", author: "runner", payload: { "workflow" => "fix" })
      store.append("r-1", type: "run.started", author: "runner", payload: {})
      store.append("r-1", type: "step.entered", author: "runner", payload: { "to" => "build", "trigger" => "start" })
      r, w = IO.pipe
      w.write("r")
      w.close
      painter = Recorder.new
      store.hold_run("r-1") do
        Wf::Tui.run(store: store, owner_key_id: "k", input: Wf::Tui::Input.new(r), painter: painter, clock: clock,
                    daemon: -> { machine(held: held.call(store)) })
      end
      r.close
      painter.frames.last.find { |l| l.start_with?("> r-1") }
    end
  end

  def test_the_loop_marks_a_live_run_the_daemon_does_not_hold
    assert_match(/  \[in a terminal\]\z/, runs_list_holding(->(_) { Set.new }))
    refute_includes runs_list_holding(->(store) { Set[[store.root, "r-1"]] }), "[in a terminal]"
  end
end
