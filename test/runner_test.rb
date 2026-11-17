# frozen_string_literal: true

require "test_helper"
require "support/acceptance"

# Runner behavior beyond the ATs, driven by inline fake-adapter scripts.
class RunnerTest < Minitest::Test
  include WfTestHelpers

  def play(script = {}, workflow: HELLO, **rest)
    script = script.merge(rest.transform_keys(&:to_s))
    with_tmp do |tmp|
      dir = File.join(tmp, "at")
      FileUtils.mkdir_p(dir)
      File.write(File.join(dir, "workflow.rb"), workflow)
      File.write(File.join(dir, "script.yml"),
                 JSON.parse(JSON.generate({ "run" => { "workflow" => "fix", "request" => "do it" } }.merge(script))).to_yaml)
      work = File.join(tmp, "work")
      FileUtils.mkdir_p(File.join(work, "sub")) # an existing relative cwd for the callable test
      at = AcceptanceRun.new(dir, work).call
      yield at, at.normalized_events
    end
  end

  def types(events) = events.map { |e| e["type"] }

  def test_blocked_exit_ends_the_run_blocked
    play("on_prompt" => [[{ "status" => "busy" }, { "post" => { "exit" => "blocked", "text" => "no access" } },
                          { "status" => "idle" }]]) do |at, events|
      assert_equal 1, at.rc
      assert_equal({ "cause" => "blocked", "reason" => "exit_blocked", "rc" => 1 }, events.last["payload"])
      refute_includes types(events)[-3..], "step.entered"
      assert_equal "no access", at.normalized_projection["result"]
    end
  end

  def test_process_gone_ends_blocked_harness_exited
    play("on_prompt" => [[{ "status" => "busy" }, { "status" => "exit" }]]) do |at, events|
      assert_equal 1, at.rc
      assert_equal %w[agent.signaled turn.ended run.ended], types(events)[-3..]
      assert_equal "exit", events[-3]["payload"]["signal"]
      assert_equal "error", events[-2]["payload"]["outcome"]
      assert_equal "harness_exited", events.last["payload"]["reason"]
      assert_equal "exit", at.normalized_projection.dig("sessions", "dev", "status")
    end
  end

  def test_never_idle_ends_blocked_no_ready
    play("status_after_launch" => "busy", "on_prompt" => []) do |at, events|
      assert_equal 1, at.rc
      assert_equal "no_ready", events.last["payload"]["reason"]
      refute_includes types(events), "turn.started"
    end
  end

  def test_unknown_status_falls_back_to_turn_timeout
    wf = HELLO.sub("workflow :fix do\n", "workflow :fix do\n  limits turn_timeout: 30, no_result_retries: 0\n")
    play({ "status_after_launch" => "unknown", "on_prompt" => [[{ "wait" => 100 }]] }, workflow: wf) do |at, events|
      assert_equal 1, at.rc
      assert_equal %w[turn.started turn.ended run.ended], types(events)[-3..]
      assert_equal "no_result", events[-2]["payload"]["outcome"]
      refute_includes types(events), "agent.signaled"
    end
  end

  def test_unknown_status_with_a_post_reports
    play("status_after_launch" => "unknown",
         "on_prompt" => [[{ "wait" => 3 }, { "post" => { "exit" => "done", "text" => "ok" } }]]) do |at, events|
      assert_equal 0, at.rc
      assert_equal %w[step.reported turn.ended step.entered run.ended], types(events)[-4..]
    end
  end

  def test_post_after_idle_edge_in_the_same_poll_counts
    play("on_prompt" => [[{ "status" => "busy" }, { "wait" => 2 }, { "post" => { "exit" => "done", "text" => "ok" } },
                          { "status" => "idle" }]]) do |at, events|
      assert_equal 0, at.rc
      assert_equal %w[agent.signaled step.reported agent.signaled turn.ended], types(events)[6..9]
    end
  end

  # One role, two different steps in a row, through one session: there is no
  # WF_STEP to go stale, the post is for the run's current step.
  def test_one_role_performs_two_steps_in_a_row_through_one_session
    wf = HELLO.sub(%(workflow :fix do\n), %(workflow :fix do\n  limits no_result_retries: 0\n))
              .sub(%(  step :build, by: :dev, prompt: "Implement the request."\n),
                   %(  step :build, by: :dev, prompt: "Implement the request."\n  step :polish, by: :dev, prompt: "Polish."\n))
    turn = [{ "status" => "busy" }, { "post" => { "exit" => "done", "text" => "ok" } }, { "status" => "idle" }]
    play({ "on_prompt" => [turn, turn] }, workflow: wf) do |at, events|
      assert_equal 1, types(events).count("session.opened")
      assert_equal %w[build polish done], events.select { |e| e["type"] == "step.entered" }.map { |e| e["payload"]["to"] }
      assert_equal [0, 0], at.adapter.post_results
      assert_equal %w[build polish], events.select { |e| e["type"] == "step.reported" }.map { |e| e["payload"]["step"] }
      assert_equal 0, at.rc
    end
  end

  def test_no_status_capability_skips_the_ready_wait
    play("capabilities" => [], "status_after_launch" => "busy",
         "on_prompt" => [[{ "post" => { "exit" => "done", "text" => "ok" } }]]) do |at, events|
      assert_equal 0, at.rc
      refute_includes types(events), "agent.signaled"
    end
  end

  def test_launch_and_cwd_callables_are_resolved_and_recorded
    wf = HELLO.sub(%(launch: "claude"), %(launch: ->(ctx) { "claude --name \#{ctx.role}" }, cwd: -> { "sub" }))
    play("on_prompt" => [[{ "post" => { "exit" => "done", "text" => "ok" } }, { "status" => "busy" }, { "status" => "idle" }]],
         workflow: wf) do |at, events|
      opened = events.find { |e| e["type"] == "session.opened" }["payload"]
      assert_equal "claude --name dev", opened["command"]
      assert_equal "TESTDIR/sub", opened["cwd"]
      env = at.adapter.launches.first[:env]
      assert_equal %w[PATH WF_ROLE WF_RUN WF_STATE_DIR WF_WORKTREE], env.keys.sort
      assert env["PATH"].start_with?("#{Wf::CLI::BIN_DIR}:")
    end
  end
  TWO_ROLES = <<~RUBY
    agent :dev,      launch: "claude"
    agent :reviewer, launch: "claude --review", cwd: "sub"

    workflow :fix do
      step :build,  by: :dev,      prompt: "Implement the request."
      step :review, by: :reviewer, prompt: "Review the change for correctness."
    end
  RUBY

  def turn_with(*actions) = [{ "status" => "busy" }, *actions, { "status" => "idle" }]

  def test_a_post_from_the_dev_tab_during_review_is_rejected_and_invisible
    script = { "roles" => {
      "dev" => { "on_prompt" => [turn_with({ "post" => { "exit" => "done", "text" => "built" } })] },
      "reviewer" => { "on_prompt" => [turn_with({ "post" => { "exit" => "done", "text" => "sneaky", "from" => "dev" } },
                                                { "post" => { "exit" => "done", "text" => "reviewed" } })] }
    } }
    play(script, workflow: TWO_ROLES) do |at, events|
      assert_equal [0, 67, 0], at.adapter.post_results
      reports = events.select { |e| e["type"] == "step.reported" }
      assert_equal [%w[agent:RUN/dev built], %w[agent:RUN/reviewer reviewed]],
                   reports.map { |e| [e["author"], e["payload"]["text"]] }
      projection = at.normalized_projection
      assert_equal "reviewed", projection["result"]
      assert_empty projection["anomalies"]
      assert_equal 0, at.rc
    end
  end

  def test_each_role_gets_its_own_launch_cwd_and_env
    script = { "roles" => {
      "dev" => { "on_prompt" => [turn_with({ "post" => { "exit" => "done", "text" => "built" } })] },
      "reviewer" => { "on_prompt" => [turn_with({ "post" => { "exit" => "done", "text" => "ok" } })] }
    } }
    play(script, workflow: TWO_ROLES) do |at, events|
      opened = events.select { |e| e["type"] == "session.opened" }.map { |e| e["payload"] }
      assert_equal [%w[dev claude TESTDIR fake-tab-1], ["reviewer", "claude --review", "TESTDIR/sub", "fake-tab-2"]],
                   opened.map { |o| o.values_at("role", "command", "cwd", "tab_id") }
      dev, reviewer = at.adapter.launches.map { |l| l[:env] }
      assert_equal %w[dev reviewer], [dev["WF_ROLE"], reviewer["WF_ROLE"]]
      refute dev.key?("WF_STEP") || reviewer.key?("WF_STEP"), "an agent's step is the run's current step, not env"
      refute reviewer.key?("WF_BASE"), "no worktree, so no base"
      assert_equal dev["WF_RUN"], reviewer["WF_RUN"]
    end
  end

  def test_with_a_worktree_the_reviewer_gets_the_base_in_its_env_and_prompt
    script = { "roles" => {
      "dev" => { "on_prompt" => [turn_with({ "post" => { "exit" => "done", "text" => "built" } })] },
      "reviewer" => { "on_prompt" => [turn_with({ "post" => { "exit" => "done", "text" => "ok" } })] }
    } }
    wf = "worktree\n#{TWO_ROLES.sub(%(, cwd: "sub"), "")}"
    play(script, workflow: wf) do |at, events|
      head = at.events.find { |e| e["type"] == "worktree.created" }["payload"]["head"]
      assert_equal [head, head], at.adapter.launches.map { |l| l[:env]["WF_BASE"] }
      dev_prompt, review_prompt = at.adapter.prompts.map { |p| p[:text] }
      refute_includes dev_prompt, "## Earlier steps", "build is the first step: nothing earlier to show"
      assert_includes review_prompt, "The run started from commit #{head} ($WF_BASE)"
      assert_includes review_prompt, "### build (done)\nbuilt"
    end
  end

  def test_earlier_steps_include_a_script_result_and_cut_long_text
    wf = <<~RUBY
      agent :dev,      launch: "claude"
      agent :reviewer, launch: "claude"

      workflow :fix do
        step :build,  by: :dev,      prompt: "Implement the request."
        step :verify, by: :script,   run: "yes | head -c 3000"
        step :review, by: :reviewer, prompt: "Review."
      end
    RUBY
    script = { "roles" => {
      "dev" => { "on_prompt" => [turn_with({ "post" => { "exit" => "done", "text" => "built" } })] },
      "reviewer" => { "on_prompt" => [turn_with({ "post" => { "exit" => "done", "text" => "ok" } })] }
    } }
    play(script, workflow: wf) do |at, _events|
      prompt = at.adapter.prompts.last[:text]
      assert_operator prompt.index("### build (done)\nbuilt"), :<, prompt.index("### verify (done)")
      sha = at.events.select { |e| e["type"] == "step.reported" }[1]["payload"]["text_ref"]
      assert_includes prompt, "[wf: cut at #{Wf::Render::EARLIER_TEXT_LIMIT} characters; full text in #{at.store.blob_path(sha)}]"
      assert_operator prompt.length, :<, 2600
    end
  end
end
