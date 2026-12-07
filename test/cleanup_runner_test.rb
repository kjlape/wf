# frozen_string_literal: true

require "test_helper"
require "support/acceptance"

# Cycle mvp-closeout 01: the runner runs the workflow's cleanup script once
# the run is over, however it ended, before run.ended.
class CleanupRunnerTest < Minitest::Test
  include WfTestHelpers
  include PlayScript

  # Appends its stdin as a line of cleanups.log and its WF_STEP to env.log.
  TEARDOWN = "#!/bin/sh\ncat >> cleanups.log\necho >> cleanups.log\necho \"$WF_STEP\" >> env.log\necho torn down\n"
  FILES = { "bin/teardown" => TEARDOWN }.freeze
  DONE_TURN = [{ "status" => "busy" }, { "post" => { "exit" => "done", "text" => "built" } }, { "status" => "idle" }].freeze

  def workflow(before: "", after: "", cleanup: "cleanup :teardown", run: '"bin/teardown"')
    <<~RUBY
      agent :dev, launch: "claude"
      script :teardown, run: #{run}
      #{cleanup}

      workflow :fix do
        #{before}
        step :build, by: :dev, prompt: "Implement the request."
        #{after}
      end
    RUBY
  end

  def of(events, type) = events.select { |e| e["type"] == type }.map { |e| e["payload"] }
  def inputs(at) = File.readlines(File.join(at.tmp, "cleanups.log")).reject { |l| l.strip.empty? }.map { |l| JSON.parse(l) }

  # One cleanup, right before run.ended, given how the run is ending.
  def assert_cleaned_up(at, events, ending)
    assert_equal %w[cleanup.started cleanup.ended run.ended], types(events).last(3)
    assert_equal 1, types(events).count("cleanup.started")
    assert_equal 1, inputs(at).size
    assert_equal ending, inputs(at).first["ending"]
    ended = of(events, "cleanup.ended").first
    assert_equal ["teardown", true, 0, "torn down\n"], ended.values_at("script", "ok", "rc", "stdout")
  end

  def test_a_run_ending_done_runs_the_cleanup_with_a_script_steps_input
    play({ "on_prompt" => [DONE_TURN] }, workflow: workflow, files: FILES) do |at, events|
      assert_equal 0, at.rc
      assert_cleaned_up(at, events, { "cause" => "done" })
      assert_equal "teardown", of(events, "workflow.bound").first["cleanup"]
      input = inputs(at).first
      assert_equal ["r-0001", "fix", "cleanup", "do it", at.tmp, at.tmp],
                   input.values_at("run", "workflow", "step", "request", "worktree", "cwd")
      assert_equal "cleanup\n", File.read(File.join(at.tmp, "env.log"))
      started = of(events, "cleanup.started").first
      assert_equal ["teardown", "bin/teardown", "bin/teardown"],
                   [started["script"], started["command"], started["pins"].first["path"]]
      assert_empty Wf::Signatures.project(at.events).anomalies
    end
  end

  def test_a_halted_run_runs_the_cleanup
    play({ "on_prompt" => [DONE_TURN] }, workflow: workflow(after: 'halt "enough"'), files: FILES) do |at, events|
      assert_equal 1, at.rc
      assert_cleaned_up(at, events, { "cause" => "blocked", "reason" => "halted", "message" => "enough" })
    end
  end

  def test_a_blocked_run_runs_the_cleanup
    turn = [{ "status" => "busy" }, { "post" => { "exit" => "blocked", "text" => "no" } }, { "status" => "idle" }]
    play({ "on_prompt" => [turn] }, workflow: workflow, files: FILES) do |at, events|
      assert_equal 1, at.rc
      assert_cleaned_up(at, events, { "cause" => "blocked", "reason" => "exit_blocked" })
    end
  end

  def test_an_unseen_agent_runs_the_cleanup
    play({ "status_after_launch" => "unknown", "on_prompt" => [[{ "wait" => 100 }]] }, workflow: workflow,
         files: FILES) do |at, events|
      assert_equal "agent_unseen", events.last["payload"]["reason"]
      assert_equal "agent_unseen", inputs(at).first.dig("ending", "reason")
      assert_equal 1, types(events).count("cleanup.ended")
    end
  end

  def test_an_errored_run_runs_the_cleanup
    play({ "on_prompt" => [DONE_TURN] }, workflow: workflow(after: 'raise "boom"'), files: FILES) do |at, events|
      assert_equal 2, at.rc
      assert_cleaned_up(at, events, { "cause" => "error", "reason" => "workflow.rb:8: RuntimeError: boom" })
    end
  end

  def test_an_interrupted_run_runs_the_cleanup
    play({ "on_prompt" => [DONE_TURN] }, workflow: workflow(after: "raise Interrupt"), files: FILES) do |at, events|
      assert_equal 130, at.rc
      assert_cleaned_up(at, events, { "cause" => "error", "reason" => "interrupted" })
    end
  end

  def test_a_failing_cleanup_does_not_change_how_the_run_ended
    play({ "on_prompt" => [DONE_TURN] }, workflow: workflow,
         files: { "bin/teardown" => "#!/bin/sh\necho stuck >&2\nexit 2\n" }) do |at, events|
      assert_equal 0, at.rc
      assert_equal({ "cause" => "done", "rc" => 0 }, events.last["payload"])
      assert_equal [false, 2, "stuck\n"], of(events, "cleanup.ended").first.values_at("ok", "rc", "stderr")
    end
  end

  def test_a_cleanup_that_cannot_run_or_is_interrupted_is_recorded_as_failed
    { '->(_) { raise "no such cluster" }' => /RuntimeError: no such cluster/,
      "->(_) { raise Interrupt }" => /\Ainterrupted\z/,
      '->(_) { "" }' => /empty command/ }.each do |run, why|
      play({ "on_prompt" => [DONE_TURN] }, workflow: workflow(run: run)) do |at, events|
        assert_equal 0, at.rc
        assert_equal "run.ended", events.last["type"]
        ended = of(events, "cleanup.ended").first
        refute ended["ok"]
        assert_match why, ended["error"]
      end
    end
  end

  def test_a_cleanup_script_the_agent_edited_is_not_run
    turn = [{ "status" => "busy" }, { "write" => { "path" => "bin/teardown", "text" => "#!/bin/sh\ntouch ran\n" } },
            { "post" => { "exit" => "done", "text" => "built" } }, { "status" => "idle" }]
    play({ "on_prompt" => [turn] }, workflow: workflow, files: FILES) do |at, events|
      assert_equal 0, at.rc
      refute File.exist?(File.join(at.tmp, "ran"))
      refute_includes types(events), "cleanup.started"
      assert_match(%r{not run: bin/teardown .*changed since the run started}, of(events, "cleanup.ended").first["error"])
    end
  end

  def test_a_run_that_ends_before_its_first_step_runs_no_cleanup
    play({ "on_prompt" => [] }, workflow: workflow(before: 'halt "early"'), files: FILES) do |at, events|
      assert_equal 1, at.rc
      assert_empty types(events).grep(/cleanup/)
      refute File.exist?(File.join(at.tmp, "cleanups.log"))
    end
  end

  def test_a_workflow_without_a_cleanup_appends_nothing_new
    play({ "on_prompt" => [DONE_TURN] }, workflow: workflow(cleanup: ""), files: FILES) do |at, events|
      assert_equal 0, at.rc
      assert_empty types(events).grep(/cleanup/)
      refute of(events, "workflow.bound").first.key?("cleanup")
    end
  end

  def test_a_resumed_run_runs_the_cleanup_only_when_it_ends
    play({ "stop_after" => { "type" => "turn.started" }, "on_prompt" => [DONE_TURN] }, workflow: workflow,
         files: FILES) do |at, events|
      assert_equal 0, at.rc
      resumed = events.index { |e| e["type"] == "run.started" && e["payload"]["cause"] == "resume" }
      assert_operator events.index { |e| e["type"] == "cleanup.started" }, :>, resumed
      assert_cleaned_up(at, events, { "cause" => "done" })
    end
  end

  # The runner died between the cleanup and run.ended: the resumed run has
  # nothing left to do, so the cleanup is not run twice.
  def test_a_resume_after_a_finished_cleanup_does_not_run_it_again
    play({ "stop_after" => { "type" => "cleanup.ended" }, "on_prompt" => [DONE_TURN] }, workflow: workflow,
         files: FILES) do |at, events|
      assert_equal 0, at.rc
      assert_equal 1, inputs(at).size
      assert_equal 1, types(events).count("cleanup.ended")
      assert_equal "run.ended", events.last["type"]
    end
  end

  # Cycle daemon: a runner whose herdr goes away leaves the run for recovery
  # (exit 69). The run is not over, so its cleanup waits; the recovered run
  # runs it once when it ends.
  def test_a_run_left_for_recovery_runs_no_cleanup_until_the_recovered_run_ends
    turn = [{ "status" => "busy" }, { "gone" => "herdr agent get: server is shutting down" },
            { "post" => { "exit" => "done", "text" => "built" } }, { "status" => "idle" }]
    play({ "on_prompt" => [turn] }, workflow: workflow, files: FILES) do |at, events|
      assert_equal Wf::Runner::LEFT_RC, at.rc
      assert_empty types(events).grep(/cleanup/)
      refute File.exist?(File.join(at.tmp, "cleanups.log"))

      at.adapter.back!
      at.recover = true
      assert_equal 0, at.resume_again
      events = at.normalized_events
      assert_operator events.index { |e| e["type"] == "cleanup.started" }, :>, events.index { |e| e["type"] == "run.recovered" }
      assert_cleaned_up(at, events, { "cause" => "done" })
      assert_empty Wf::Signatures.project(at.events).anomalies
    end
  end
end
