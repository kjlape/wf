# frozen_string_literal: true

require "test_helper"
require "wf/tui"

# tui-v2 03: d dismisses a blocked run, c cleans a run, from the TUI.
class TuiBlockedRunsTest < Minitest::Test
  E = Wf::Views::Inbox::Entry
  NOW = Time.utc(2026, 11, 18, 12, 0, 0)

  def blocked(run = "r-2", text: "not delivered: gate\nmore\n")
    E.new(kind: :blocked, run: run, step: "deliver", reason: "exit_escalate", text: text)
  end

  def waiting(run = "r-1")
    E.new(kind: :waiting, run: run, step: "approve", question: "Ship it?", exits: %w[approve changes], waiting: 60,
          bound_key_id: "k", read_only: false)
  end

  def app(*entries)
    Wf::Tui::App.new(owner_key_id: "k", state_dir: "/s").update(Wf::Tui::App::Poll.new(entries: entries, now: NOW))
  end

  def frame(a, width: 80, height: 16) = Wf::Tui::Frame.build(a, width: width, height: height).map(&:rstrip)
  def row(run) = Wf::Views::Runs::Row.new(run: run, workflow: "fix", state: :done, step: "deliver", age: 60)

  # App

  def test_d_on_a_blocked_entry_opens_the_dismiss_form
    a = app(blocked).update("d")
    assert_equal :form, a.mode
    assert_equal :dismiss, a.form.kind
    assert_equal [], a.form.exits
    assert_equal "not delivered: gate\nmore\n", a.form.question
    lines = frame(a)
    assert_includes lines, "dismiss r-2  deliver  exit_escalate"
    assert_includes lines, "not delivered: gate"
    assert_equal Wf::Tui::Frame::DISMISS_HELP, lines.last
  end

  def test_d_on_another_entry_says_only_a_blocked_run_can_be_dismissed
    a = app(waiting).update("d")
    assert_equal :inbox, a.mode
    assert_equal "only a blocked run can be dismissed", a.notice
  end

  def test_ctrl_s_asks_for_a_dismiss_submit_and_the_note_may_be_empty
    a = app(blocked).update("d").update(:submit)
    assert_equal Wf::Tui::App::Submit.new(run: "r-2", exit: nil, text: "", kind: :dismiss), a.submit
    typed = "by hand".chars.reduce(app(blocked).update("d")) { |s, c| s.update(c) }.update(:submit)
    assert_equal "by hand", typed.submit.text
  end

  def test_an_ok_shows_dismissed_and_a_rejection_stays_on_the_form
    a = app(blocked).update("d").update(:submit)
    ok = a.update(Wf::Tui::App::Answered.new(Wf::Actions::Dismiss::Ok.new({ "id" => "x" })))
    assert_equal :inbox, ok.mode
    assert_equal "dismissed r-2", ok.notice
    assert_nil ok.form
    no = a.update(Wf::Tui::App::Answered.new(Wf::Actions::Dismiss::Rejected.new(3, "wf: nope.\nwf: nothing was recorded.")))
    assert_equal :form, no.mode
    assert_includes frame(no), "wf: nope."
  end

  def test_d_on_the_run_view_of_a_blocked_run_and_esc_goes_back_there
    a = app(blocked).update("v").update("d")
    assert_equal :dismiss, a.form.kind
    assert_equal :run, a.update(:escape).mode
    other = app(waiting).update("v").update("d")
    assert_equal "only a blocked run can be dismissed", other.notice
  end

  def test_ctrl_o_on_the_dismiss_form_reads_the_blocked_text
    p = app(blocked).update("d").update(:open)
    assert_equal :pager, p.mode
    assert_equal "r-2  deliver  blocked: exit_escalate", p.pager.title
  end

  def test_c_on_the_runs_list_asks_for_a_clean_of_the_selected_run
    a = app.update("r").update(Wf::Tui::App::Poll.new(entries: [], now: NOW, runs: [row("r-5"), row("r-4")]))
    a = a.update(:down).update("c")
    assert_equal Wf::Tui::App::Clean.new(run: "r-4"), a.clean
    done = a.update(Wf::Tui::App::Cleaned.new(text: "r-4: cleaned: removed worktree /w"))
    assert_nil done.clean
    assert_equal :runs, done.mode
    assert_equal "r-4: cleaned: removed worktree /w", frame(done).last
  end

  def test_c_on_the_run_view_asks_for_a_clean_of_that_run
    assert_equal Wf::Tui::App::Clean.new(run: "r-2"), app(blocked).update("v").update("c").clean
  end

  def test_c_on_an_empty_runs_list_does_nothing
    a = app.update("r").update(Wf::Tui::App::Poll.new(entries: [], now: NOW, runs: []))
    assert_nil a.update("c").clean
  end

  # Frame: help lines

  def test_the_inbox_help_says_d_dismiss_only_on_a_blocked_entry
    assert_includes frame(app(blocked)).last, "d dismiss"
    refute_includes frame(app(waiting)).last, "d dismiss"
  end

  def test_the_runs_list_and_run_view_help_say_c_clean
    assert_includes Wf::Tui::Frame::RUNS_HELP, "c clean"
    assert_includes Wf::Tui::Frame::RUN_HELP, "c clean"
    assert_operator Wf::Tui::Frame::RUN_HELP.length, :<=, 80
  end

  # The loop

  def test_a_dismiss_submit_calls_actions_dismiss_with_the_run_note_and_key
    calls = []
    dismiss = ->(**kw) { calls << kw; Wf::Actions::Dismiss::Ok.new({}) }
    s = Wf::Tui::App::Submit.new(run: "r-2", exit: nil, text: "by hand", kind: :dismiss)
    result = Wf::Tui.submit(:store, s, :key, dismiss: dismiss)
    assert_kind_of Wf::Actions::Dismiss::Ok, result
    assert_equal [{ store: :store, run: "r-2", text: "by hand", key: :key }], calls
  end

  class Recorder
    attr_reader :frames

    def initialize = @frames = []
    def size = [10, 100]
    def open = nil
    def close = nil
    def paint(lines) = @frames << lines.map(&:rstrip)
  end

  def test_the_loop_cleans_through_the_injected_clean_and_shows_its_line
    clock = Wf::FakeClock.new
    with_store(clock) do |store|
      store.append("r-1", type: "workflow.bound", author: "runner", payload: { "workflow" => "fix", "digest" => "d" })
      store.append("r-1", type: "run.ended", author: "runner", payload: { "cause" => "done" })
      r, w = IO.pipe
      w.write("rc")
      w.close
      asked = []
      painter = Recorder.new
      Wf::Tui.run(store: store, owner_key_id: "k", input: Wf::Tui::Input.new(r), painter: painter, clock: clock,
                  clean: ->(run) { asked << run; "#{run}: cleaned: closed 1 tab" })
      assert_equal ["r-1"], asked
      assert(painter.frames.any? { |f| f.last == "r-1: cleaned: closed 1 tab" })
    ensure
      r&.close
    end
  end

  def test_a_dismissed_run_shows_dismissed_in_the_runs_list
    clock = Wf::FakeClock.new
    with_store(clock) do |store|
      key = Wf::OwnerKey.init!(File.join(store.root, "..", "key"))
      store.append("r-1", type: "workflow.bound", author: "runner", payload: { "workflow" => "fix", "digest" => "d" })
      store.append("r-1", type: "principal.bound", author: "runner",
                          payload: { "role" => "owner", "key_id" => key.key_id, "public_key" => key.public_key })
      store.append("r-1", type: "run.ended", author: "runner", payload: { "cause" => "blocked", "reason" => "no_ready" })
      assert_equal :blocked, Wf::Views::Runs.build(store, now: clock.now).first.state
      assert_kind_of Wf::Actions::Dismiss::Ok, Wf::Actions::Dismiss.call(store: store, run: "r-1", text: "", key: key)
      assert_equal :dismissed, Wf::Views::Runs.build(store, now: clock.now).first.state
    end
  end

  def with_store(clock)
    Dir.mktmpdir("wf-tui-blocked") do |dir|
      yield Wf::Store.new(File.join(File.realpath(dir), ".wf"), clock: clock)
    end
  end
end
