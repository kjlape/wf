# frozen_string_literal: true

require "test_helper"
require "support/acceptance"

# Cycle mvp-closeout 01: `wf show` lists the cleanup like a script step.
class CleanupShowTest < Minitest::Test
  include WfTestHelpers
  include PlayScript

  SOURCE = <<~RUBY
    script :ok, run: "true"
    script :teardown, run: "bin/teardown"
    cleanup :teardown

    workflow :fix do
      step :verify, by: :ok
    end
  RUBY

  def view(at) = Wf::Views::Run.build(at.store, run: "r-0001", now: at.clock.now)

  def test_the_cleanup_is_a_row_after_the_steps_with_its_output
    play({ "on_prompt" => [] }, workflow: SOURCE, files: { "bin/teardown" => "#!/bin/sh\necho torn down\n" }) do |at, _|
      v = view(at)
      assert_equal [["verify", "script true", "done"], ["done", nil, nil], ["cleanup", "script teardown", "done"]],
                   v.steps.map { |s| [s.step, s.by, s.outcome] }
      row = v.steps.last
      assert_equal ["done", "torn down\n"], [row.trigger, at.store.blob(row.ref)]
      assert_match(/^  cleanup +script teardown +done +done /, Wf::Views::Run.render(v))
    end
  end

  def test_a_failed_cleanup_says_failed
    play({ "on_prompt" => [] }, workflow: SOURCE, files: { "bin/teardown" => "#!/bin/sh\nexit 1\n" }) do |at, _|
      assert_equal "failed", view(at).steps.last.outcome
    end
  end

  # The runner died during its cleanup: the log has no cleanup.ended.
  def test_a_cleanup_with_no_end_in_a_running_run_is_open
    Dir.mktmpdir("wf-cleanup-show") do |tmp|
      store = Wf::Store.new(File.join(File.realpath(tmp), ".wf"), clock: Wf::FakeClock.new)
      a = ->(type, payload) { store.append("r-1", type: type, author: "runner", payload: payload) }
      a.("workflow.bound", { "workflow" => "fix", "digest" => "d", "cleanup" => "teardown" })
      a.("run.started", { "cause" => "start" })
      a.("step.entered", { "from" => nil, "to" => "verify", "trigger" => "start", "script" => true })
      a.("cleanup.started", { "script" => "teardown", "command" => "bin/teardown", "pins" => [] })
      v = Wf::Views::Run.build(store, run: "r-1", now: Wf::FakeClock.new.now)
      assert_equal [["verify", nil], ["cleanup", "open"]], v.steps.map { |s| [s.step, s.outcome] }
    end
  end

  # Cycle daemon's events beside the cleanup's, in a log written by hand.
  def a_log
    Dir.mktmpdir("wf-cleanup-show") do |tmp|
      clock = Wf::FakeClock.new
      store = Wf::Store.new(File.join(File.realpath(tmp), ".wf"), clock: clock)
      a = ->(type, payload) { store.append("r-1", type: type, author: "runner", payload: payload) }
      a.("workflow.bound", { "workflow" => "fix", "digest" => "d", "cleanup" => "teardown" })
      a.("run.started", { "cause" => "start" })
      a.("step.entered", { "from" => nil, "to" => "verify", "trigger" => "start", "script" => true })
      yield a, -> { [Wf::Views::Run.build(store, run: "r-1", now: clock.now), Wf::Signatures.project(store.events("r-1"))] }
    end
  end

  def test_a_paused_run_has_its_step_open_and_no_cleanup_row
    a_log do |a, view|
      a.("run.paused", { "by" => "owner", "why" => "kernel update", "stop" => "s-0001", "waiting" => nil })
      v, s = view.call
      assert_equal [["verify", "open"]], v.steps.map { |x| [x.step, x.outcome] }
      assert_match(/^state: +paused /, Wf::Views::Run.render(v))
      assert_empty s.anomalies
    end
  end

  def test_a_paused_then_resumed_run_that_ended_shows_its_cleanup_after_the_steps
    a_log do |a, view|
      a.("run.paused", { "by" => "owner", "why" => "kernel update", "stop" => "s-0001", "waiting" => nil })
      a.("run.resumed", { "by" => "owner", "paused_seq" => 4 })
      a.("run.recovered", { "by" => "daemon", "step" => "verify", "kind" => "script", "rerun" => true, "last_event_at" => "t" })
      a.("run.started", { "cause" => "resume" })
      a.("step.entered", { "from" => "verify", "to" => "done", "trigger" => "done" })
      a.("cleanup.started", { "script" => "teardown", "command" => "bin/teardown", "pins" => [] })
      a.("cleanup.ended", { "script" => "teardown", "ok" => true, "rc" => 0 })
      a.("run.ended", { "cause" => "done", "rc" => 0 })
      v, s = view.call
      assert_equal %w[verify done cleanup], v.steps.map(&:step)
      assert_equal %w[done done], [v.steps.last.trigger, v.steps.last.outcome]
      assert_equal :done, s.state
      assert_empty s.anomalies
    end
  end

  # The daemon could not resume the run (run.not_resumed); the owner then
  # abandoned it with wf clean --force, which ran its cleanup. The run is
  # over: the not-resumed note no longer applies, and the cleanup row says how
  # it ended.
  def test_a_run_not_resumed_then_abandoned_shows_its_cleanup_and_no_longer_a_not_resumed_note
    a_log do |a, view|
      a.("run.not_resumed", { "by" => "daemon", "cause" => "recover", "reason" => "herdr is unreachable" })
      a.("cleanup.started", { "script" => "teardown", "command" => "bin/teardown", "pins" => [] })
      a.("cleanup.ended", { "script" => "teardown", "ok" => true, "rc" => 0 })
      a.("run.ended", { "cause" => "error", "reason" => "abandoned", "rc" => 1 })
      v, s = view.call
      assert_equal %w[cleanup error done], [v.steps.last.step, v.steps.last.trigger, v.steps.last.outcome]
      refute_match(/not resumed/, Wf::Views::Run.render(v))
      assert_nil s.not_resumed
      assert_empty s.anomalies
    end
  end
end
