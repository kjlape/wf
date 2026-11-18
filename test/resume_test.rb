# frozen_string_literal: true

require "test_helper"
require "support/acceptance"

# Cycle resume 01: a run whose runner died between steps carries on from its
# log. The "death" is a StoppingStore (support/acceptance.rb): it raises after
# the event stop_after: names, so no run.ended is written.
class ResumeTest < Minitest::Test
  include WfTestHelpers
  include PlayScript

  WORKFLOW = <<~RUBY
    agent :dev, launch: "claude"
    agent :reviewer, launch: "claude"

    workflow :fix do
      step :build, by: :dev, prompt: "Implement the request."
      step :review, by: :reviewer, prompt: "Review the change."
    end
  RUBY

  DEV = { "status_after_launch" => "idle",
          "on_prompt" => [[{ "status" => "busy" }, { "post" => { "exit" => "done", "text" => "built" } },
                           { "status" => "idle" }]] }.freeze
  REVIEWER = { "status_after_launch" => "idle",
               "on_prompt" => [[{ "status" => "busy" }, { "post" => { "exit" => "done", "text" => "fine" } },
                                { "status" => "idle" }]] }.freeze
  ROLES = { "dev" => DEV, "reviewer" => REVIEWER }.freeze

  def resumed(stop_after, workflow: WORKFLOW, resume_source: nil, roles: ROLES, &)
    with_tmp do |tmp|
      dir = File.join(tmp, "at")
      FileUtils.mkdir_p(dir)
      File.write(File.join(dir, "workflow.rb"), workflow)
      File.write(File.join(dir, "script.yml"),
                 { "run" => { "workflow" => "fix", "request" => "do it" }, "stop_after" => stop_after,
                   "roles" => roles }.to_yaml)
      work = File.join(tmp, "work")
      FileUtils.mkdir_p(work)
      at = AcceptanceRun.new(dir, work).call { |a| a.resume_source = resume_source }
      yield at, at.events
    end
  end

  def entered(events) = events.select { |e| e["type"] == "step.entered" }.map { |e| e["payload"]["to"] }
  def types(events) = events.map { |e| e["type"] }

  def test_stopped_after_build_reported_goes_on_to_review_without_prompting_build_again
    resumed({ "type" => "step.reported", "step" => "build" }) do |at, events|
      assert_equal 0, at.rc
      resume = events.index { |e| e["type"] == "run.started" && e["payload"]["cause"] == "resume" }
      assert_equal "step.reported", events[resume - 1]["type"]
      assert_equal "step.entered", events[resume + 1]["type"]
      assert_equal "review", events[resume + 1]["payload"]["to"]
      assert_equal "build", events[resume + 1]["payload"]["from"]
      assert_equal %w[build review done], entered(events)
      prompts = events.select { |e| e["type"] == "turn.started" }.map { |e| e["payload"]["role"] }
      assert_equal %w[dev reviewer], prompts
      assert_equal "done", events.last["payload"]["cause"]
      assert_equal "done", Wf::Signatures.project(events).state.to_s
    end
  end

  def test_the_resume_event_records_the_cause_and_the_request
    resumed({ "type" => "step.reported", "step" => "build" }) do |at, events|
      started = events.select { |e| e["type"] == "run.started" }
      assert_equal %w[start resume], started.map { |e| e["payload"]["cause"] }
      assert_equal at.store.blob(started[0]["payload"]["request_ref"]), at.store.blob(started[1]["payload"]["request_ref"])
      assert_equal Wf::VERSION, started[1]["payload"]["runner_version"]
    end
  end

  def test_stopped_right_after_reviews_step_entered_does_not_enter_it_twice
    resumed({ "type" => "step.entered", "to" => "review" }) do |at, events|
      assert_equal 0, at.rc
      assert_equal %w[build review done], entered(events)
      assert_equal %w[dev reviewer], events.select { |e| e["type"] == "turn.started" }.map { |e| e["payload"]["role"] }
      assert_equal "done", events.last["payload"]["cause"]
    end
  end

  def test_stopped_before_the_first_step_runs_it_live
    resumed({ "type" => "run.started" }) do |at, events|
      assert_equal 0, at.rc
      assert_equal %w[start resume], events.select { |e| e["type"] == "run.started" }.map { |e| e["payload"]["cause"] }
      assert_equal %w[build review done], entered(events)
      assert_equal "start", events.find { |e| e["type"] == "step.entered" }["payload"]["trigger"]
    end
  end

  def test_stopped_after_the_last_step_entered_done_only_ends_the_run
    resumed({ "type" => "step.entered", "to" => "done" }) do |at, events|
      assert_equal 0, at.rc
      assert_equal %w[build review done], entered(events)
      assert_equal "run.ended", events.last["type"]
      assert_equal 2, types(events).count("turn.started")
    end
  end

  # A loop that breaks on entries(:build) == 2 sees, while replaying, what it
  # saw the first time.
  LOOP = <<~RUBY
    agent :dev, launch: "claude"

    workflow :fix do
      loop do
        r = step :build, by: :dev, prompt: "Implement the request.", exits: %w[done retry]
        break if r.exit == :done || entries(:build) == 2
      end
    end
  RUBY

  def test_entries_during_the_replay_return_what_they_did_the_first_time
    again = [{ "status" => "busy" }, { "post" => { "exit" => "retry", "text" => "again" } }, { "status" => "idle" }]
    done = [{ "status" => "busy" }, { "post" => { "exit" => "retry", "text" => "still" } }, { "status" => "idle" }]
    roles = { "dev" => { "status_after_launch" => "idle", "on_prompt" => [again, done] } }
    resumed({ "type" => "step.entered", "to" => "done" }, workflow: LOOP, roles: roles) do |at, events|
      assert_equal 0, at.rc
      assert_equal %w[build build done], entered(events)
      assert_equal 2, types(events).count("turn.started")
    end
  end

  def blocked_reason(events) = events.last["payload"]

  def test_a_different_next_step_diverges
    source = WORKFLOW.sub(":review, by: :reviewer", ":qa, by: :reviewer")
    resumed({ "type" => "step.entered", "to" => "review" }, resume_source: source) do |at, events|
      assert_equal 1, at.rc
      ended = blocked_reason(events)
      assert_equal "blocked", ended["cause"]
      assert_equal "diverged", ended["reason"]
      assert_match(/\Astep :qa at workflow\.rb:\d+, but the log entered :review at #\d+\z/, ended["message"])
      assert_equal %w[build review], entered(events)
    end
  end

  def test_a_different_first_step_name_diverges_while_replaying
    source = WORKFLOW.sub(":build, by: :dev", ":make, by: :dev")
    resumed({ "type" => "step.reported", "step" => "build" }, resume_source: source) do |at, events|
      assert_equal "diverged", blocked_reason(events)["reason"]
      assert_match(/\Astep :make at workflow\.rb:\d+, but the log entered :build at #\d+\z/, blocked_reason(events)["message"])
    end
  end

  def test_different_exits_diverge
    source = WORKFLOW.sub(%(prompt: "Review the change."), %(prompt: "Review the change.", exits: %w[done changes]))
    resumed({ "type" => "step.entered", "to" => "review" }, resume_source: source) do |at, events|
      assert_equal "diverged", blocked_reason(events)["reason"]
      assert_match(/but the log entered :review at #\d+/, blocked_reason(events)["message"])
      assert_equal 1, at.rc
    end
  end

  def test_a_block_that_returns_early_diverges
    source = "agent :dev, launch: \"claude\"\n\nworkflow :fix do\n  step :build, by: :dev, prompt: \"Implement the request.\"\nend\n"
    resumed({ "type" => "step.entered", "to" => "review" }, resume_source: source) do |at, events|
      assert_equal "diverged", blocked_reason(events)["reason"]
      assert_match(/ended after 1 step.*log entered :review at #\d+/, blocked_reason(events)["message"])
      assert_equal 1, at.rc
    end
  end

  def test_a_block_that_halts_early_diverges
    source = "agent :dev, launch: \"claude\"\n\nworkflow :fix do\n  step :build, by: :dev, prompt: \"x\"\n  halt \"no\"\nend\n"
    resumed({ "type" => "step.entered", "to" => "review" }, resume_source: source) do |_at, events|
      assert_equal "diverged", blocked_reason(events)["reason"]
    end
  end
end
