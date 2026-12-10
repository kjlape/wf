# frozen_string_literal: true

require "test_helper"

# Wf::Views::Runs.build: every run in the state directory, newest first, with its state.
class RunsViewTest < Minitest::Test
  def setup
    @tmp = File.realpath(Dir.mktmpdir("wf-runs"))
    @clock = Wf::FakeClock.new
    @store = Wf::Store.new(File.join(@tmp, ".wf"), clock: @clock)
  end

  def teardown = FileUtils.rm_rf(@tmp)

  def append(run, type, payload) = @store.append(run, type: type, author: "runner", payload: payload)

  def started(run, workflow: "fix")
    append(run, "workflow.bound", { "workflow" => workflow, "digest" => "d" })
    append(run, "run.started", { "cause" => "start" })
    append(run, "step.entered", { "from" => nil, "to" => "build", "trigger" => "start", "turn" => 0 })
  end

  def test_newest_first_with_workflow_state_step_and_age
    started("r-1")
    append("r-1", "run.ended", { "cause" => "blocked", "reason" => "no_ready" })
    @clock.sleep(60)
    started("r-2", workflow: "gated")
    rows = Wf::Views::Runs.build(@store, now: @clock.now + 60)
    assert_equal [["r-2", "gated", :stale, "build", 60], ["r-1", "fix", :blocked, "build", 120]],
                 rows.map { |r| [r.run, r.workflow, r.state, r.step, r.age] }
  end

  def test_the_live_run_is_running
    started("r-1")
    @store.hold_run("r-1") do
      assert_equal [:running], Wf::Views::Runs.build(@store, now: @clock.now).map(&:state)
    end
  end

  # r-1 crashed without run.ended; the lock names r-2. Then the reverse: the
  # lock, not the start time, picks the live run.
  def test_the_lock_names_the_live_run_and_any_other_running_run_is_stale
    started("r-1")
    @clock.sleep(60)
    started("r-2")
    states = ->(live) { @store.hold_run(live) { Wf::Views::Runs.build(@store, now: @clock.now).map { |r| [r.run, r.state] } } }
    assert_equal [["r-2", :running], ["r-1", :stale]], states.call("r-2")
    assert_equal [["r-2", :stale], ["r-1", :running]], states.call("r-1")
  end

  def test_two_live_runs_are_both_running_and_a_third_is_stale
    started("r-1")
    @clock.sleep(60)
    started("r-2")
    @clock.sleep(60)
    started("r-3")
    rows = @store.hold_run("r-1") { @store.hold_run("r-3") { Wf::Views::Runs.build(@store, now: @clock.now) } }
    assert_equal [["r-3", :running], ["r-2", :stale], ["r-1", :running]], rows.map { |r| [r.run, r.state] }
  end

  def test_no_runs
    assert_equal [], Wf::Views::Runs.build(@store, now: @clock.now)
  end
  def test_a_paused_run_is_paused_not_stale
    started("r-1")
    append("r-1", "run.paused", { "by" => "owner", "why" => nil, "stop" => "s-1a2b", "waiting" => nil })
    assert_equal [:paused], Wf::Views::Runs.build(@store, now: @clock.now).map(&:state)
  end

  # held: the [root, run] pairs the daemon holds. A live run not among them is
  # held by a terminal; nil (the daemon could not be asked) marks nothing.
  def test_a_live_run_the_daemon_does_not_hold_is_in_a_terminal
    started("r-1")
    @clock.sleep(60)
    started("r-2")
    @clock.sleep(60)
    started("r-3")
    held = Set[[@store.root, "r-2"]]
    rows = @store.hold_run("r-1") do
      @store.hold_run("r-2") { Wf::Views::Runs.build(@store, now: @clock.now, held: held) }
    end
    assert_equal [["r-3", :stale, false], ["r-2", :running, false], ["r-1", :running, true]],
                 rows.map { |r| [r.run, r.state, r.terminal] }
  end

  def test_without_the_daemons_set_no_run_is_marked
    started("r-1")
    rows = @store.hold_run("r-1") { Wf::Views::Runs.build(@store, now: @clock.now) }
    assert_equal [false], rows.map(&:terminal)
  end
end
