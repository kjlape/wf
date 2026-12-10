# frozen_string_literal: true

require "test_helper"
require "wf/tui"

# tui-v2 06: herdr notifications for new inbox entries, and g on the run view.
class TuiHerdrTest < Minitest::Test
  E = Wf::Views::Inbox::Entry
  V = Wf::Views::Run
  NOW = Time.utc(2026, 11, 18, 12, 0, 0)

  def view(steps, sessions)
    V::View.new(header: V::Header.new(run: "r-1", workflow: "fix", state: :running, step: steps.last.step),
                steps: steps, sessions: sessions, anomalies: [], tail: [], question: nil)
  end

  def step(name, by, human: false) = V::Step.new(step: name, by: by, human: human)

  def run_view(steps, sessions)
    a = Wf::Tui::App.new(owner_key_id: "k", state_dir: "/s")
                    .update(Wf::Tui::App::Poll.new(entries: [E.new(kind: :blocked, run: "r-1", step: "x", reason: "r")], now: NOW))
                    .update("v")
    a.update(Wf::Tui::App::Poll.new(entries: a.entries, now: NOW, view: view(steps, sessions)))
  end

  # App

  def test_g_on_an_agent_step_asks_to_focus_its_tab
    a = run_view([step("build", "dev"), step("review", "reviewer")],
                 [V::Session.new(role: "dev", window: "w1:t2"), V::Session.new(role: "reviewer", window: "w1:t3")])
    assert_equal Wf::Tui::App::Focus.new(tab: "w1:t2", role: "dev"), a.update("g").focus
    assert_equal Wf::Tui::App::Focus.new(tab: "w1:t3", role: "reviewer"), a.update(:down).update("g").focus
  end

  def test_g_on_a_human_or_script_step_or_one_without_a_session_gives_the_notice
    a = run_view([step("approve", "human owner", human: true), step("verify", "script bin/verify"), step("build", "dev"),
                  step("done", nil)], [])
    assert_equal "no tab for approve", a.update("g").notice
    assert_equal "no tab for verify", a.update(:down).update("g").notice
    assert_equal "no tab for build", a.update(:down).update(:down).update("g").notice
    assert_equal "no tab for done", a.update(:down).update(:down).update(:down).update("g").notice
    assert_nil a.update("g").focus
  end

  def test_focused_and_a_closed_tab
    a = run_view([step("build", "dev")], [V::Session.new(role: "dev", window: "w1:t2")]).update("g")
    assert_nil a.update(Wf::Tui::App::Focused.new(text: nil)).focus
    assert_equal "dev's tab is closed", a.update(Wf::Tui::App::Focused.new(text: "dev's tab is closed")).notice
  end

  def test_the_run_view_help_says_g_tab
    assert_includes Wf::Tui::Frame::RUN_HELP, "g tab"
    assert_operator Wf::Tui::Frame::RUN_HELP.length, :<=, 80
  end

  # The loop, with the fake adapter

  class Recorder
    attr_reader :frames

    def initialize = @frames = []
    def size = [12, 100]
    def open = nil
    def close = nil
    def paint(lines) = @frames << lines.map(&:rstrip)
  end

  # Each wait advances the clock past the interval, runs that turn's hook,
  # and then gives that turn's key; after the last one it quits.
  class Turns
    def initialize(clock, turns)
      @clock = clock
      @turns = turns
    end

    def next_event(timeout)
      @clock.sleep(timeout)
      return :quit if @turns.empty?

      hook, key = @turns.shift
      hook&.call
      key
    end
  end

  def setup
    @tmp = File.realpath(Dir.mktmpdir("wf-tui-herdr"))
    @clock = Wf::FakeClock.new
    @store = Wf::Store.new(File.join(@tmp, ".wf"), clock: @clock)
  end

  def teardown = FileUtils.rm_rf(@tmp)

  def adapter(caps = %w[status notify]) = Wf::Adapters::Fake.new({ "capabilities" => caps }, clock: @clock, post: ->(*) { 0 })

  def blocked(run, step: "build")
    a = ->(type, payload) { @store.append(run, type: type, author: "runner", payload: payload) }
    a.call("workflow.bound", { "workflow" => "fix", "digest" => "d" })
    a.call("run.started", { "cause" => "start" })
    a.call("step.entered", { "from" => nil, "to" => step })
    a.call("run.ended", { "cause" => "blocked", "reason" => "no_ready", "message" => "first\nsecond" })
  end

  def loop_with(adapter, turns, frames: Recorder.new)
    Wf::Tui.run(store: @store, owner_key_id: "k", input: Turns.new(@clock, turns), painter: frames, clock: @clock,
                adapter: adapter)
    frames
  end

  def test_new_entries_notify_once_and_the_first_polls_do_not
    blocked("r-1")
    a = adapter
    loop_with(a, [[-> { blocked("r-2") }, nil], [nil, nil], [nil, nil]])
    assert_equal 1, a.notifications.size
    n = a.notifications.first
    assert_equal "wf: r-2 blocked", n[:title]
    assert_match(/\Abuild: /, n[:body])
  end

  def test_a_new_step_of_the_same_run_notifies_again
    a = adapter
    loop_with(a, [[-> { blocked("r-1", step: "build") }, nil], [-> { blocked("r-1", step: "deliver") }, nil], [nil, nil]])
    assert_equal ["build", "deliver"], a.notifications.map { |n| n[:body].split(":").first }
  end

  def test_a_notify_error_does_not_stop_the_loop
    a = adapter
    a.define_singleton_method(:notify) { |**| raise Wf::Adapter::Error, "herdr: down" }
    frames = loop_with(a, [[-> { blocked("r-1") }, nil], [-> { blocked("r-2") }, nil], [nil, nil]])
    assert(frames.frames.last.any? { |l| l.include?("r-2") })
  end

  def test_an_adapter_without_notify_is_never_called
    a = adapter(%w[status])
    called = false
    a.define_singleton_method(:notify) { |**| called = true }
    loop_with(a, [[-> { blocked("r-1") }, nil], [nil, nil]])
    refute called
  end

  def test_the_loop_focuses_through_the_adapter_or_says_the_tab_is_closed
    a = ->(type, payload) { @store.append("r-1", type: type, author: "runner", payload: payload) }
    a.call("workflow.bound", { "workflow" => "fix", "digest" => "d" })
    a.call("run.started", { "cause" => "start" })
    a.call("step.entered", { "from" => nil, "to" => "build" })
    a.call("session.opened", { "role" => "dev", "tab_id" => "t1", "pane_id" => "p1" })
    a.call("turn.started", { "role" => "dev", "turn" => 1 })
    a.call("run.ended", { "cause" => "blocked", "reason" => "no_ready" })
    fake = Wf::Adapters::Fake.new({ "capabilities" => %w[status notify], "open_tabs" => ["t1"] }, clock: @clock, post: ->(*) { 0 })
    loop_with(fake, [[nil, "v"], [nil, nil], [nil, "g"]])
    assert_equal ["t1"], fake.focused
    fake.close(Wf::Adapter::Handle.new("t1", nil))
    frames = loop_with(fake, [[nil, "v"], [nil, nil], [nil, "g"], [nil, nil]])
    assert_equal ["t1"], fake.focused
    assert(frames.frames.any? { |f| f.last == "dev's tab is closed" })
  end
end
