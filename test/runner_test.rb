# frozen_string_literal: true

require "test_helper"
require "support/acceptance"

# Runner behavior beyond the ATs, driven by inline fake-adapter scripts.
class RunnerTest < Minitest::Test
  include WfTestHelpers
  include PlayScript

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

  # A clean reboot stops herdr under a running run: the run is not ended but
  # left running and unheld, as a crash leaves it, for recovery or wf resume.
  def test_the_mux_going_away_mid_turn_leaves_the_run_for_recovery
    play("on_prompt" => [[{ "status" => "busy" }, { "gone" => "herdr agent get: server is shutting down" }]]) do |at, events|
      assert_equal Wf::Runner::LEFT_RC, at.rc
      refute_includes types(events), "run.ended"
      assert_equal "agent.signaled", types(events).last
      assert_predicate Wf::Signatures.project(at.events), :running?
      assert_includes at.log.string, "wf: herdr went away (herdr agent get: server is shutting down); " \
                                     "run r-0001 left for recovery (wf resume r-0001)\n"
    end
  end

  def test_a_run_left_when_the_mux_went_away_resumes_and_adopts_its_tab_once_it_is_back
    turn = [{ "status" => "busy" }, { "gone" => "herdr agent get: server is shutting down" },
            { "post" => { "exit" => "done", "text" => "built" } }, { "status" => "idle" }]
    play("on_prompt" => [turn]) do |at, _events|
      assert_equal Wf::Runner::LEFT_RC, at.rc
      at.adapter.back!
      assert_equal 0, at.resume_again
      events = at.normalized_events
      assert_equal [false, true], events.select { |e| e["type"] == "session.opened" }.map { |e| e.dig("payload", "adopted") }
      assert_equal({ "cause" => "done", "rc" => 0 }, events.last["payload"])
    end
  end

  # A workflow's own rescue cannot swallow it and carry on without the mux.
  def test_a_workflow_rescue_does_not_swallow_the_mux_going_away
    wf = <<~RUBY
      agent :dev, launch: "claude"

      workflow :fix do
        begin
          step :build, by: :dev, prompt: "Implement the request."
        rescue StandardError
          halt "swallowed"
        end
      end
    RUBY
    play({ "on_prompt" => [[{ "status" => "busy" }, { "gone" => "herdr went away" }]] }, workflow: wf) do |at, events|
      assert_equal Wf::Runner::LEFT_RC, at.rc
      refute_includes types(events), "run.ended"
    end
  end

  def test_an_error_in_a_helper_names_the_helper
    wf = "require_relative \"lib/oops\"\n#{HELLO.sub("workflow :fix do\n", "workflow :fix do\n  Oops.go\n")}"
    play({ "on_prompt" => [] }, workflow: wf, files: { "lib/oops.rb" => "module Oops\n  def self.go = raise(\"no\")\nend\n" }) do |at, events|
      assert_equal 2, at.rc
      assert_equal "lib/oops.rb:2: RuntimeError: no", events.last["payload"]["reason"]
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
    wf = HELLO.sub("workflow :fix do\n", "workflow :fix do\n  limits turn_timeout: 300\n")
    play({ "status_after_launch" => "unknown",
           "on_prompt" => [[{ "wait" => 3 }, { "post" => { "exit" => "done", "text" => "ok" } }]] }, workflow: wf) do |at, events|
      assert_equal 0, at.rc
      assert_equal %w[step.reported turn.ended step.entered run.ended], types(events)[-4..]
    end
  end

  # Decoupling 07: an agent the adapter cannot see (status unknown through
  # start-up) ends the run before its first turn, naming it, unless the
  # workflow chose a turn_timeout for agents without status.
  def test_an_agent_the_adapter_cannot_see_ends_the_run_at_its_first_turn
    play("status_after_launch" => "unknown", "on_prompt" => [[{ "wait" => 100 }]]) do |at, events|
      assert_equal 1, at.rc
      ended = events.last
      assert_equal "agent_unseen", ended["payload"]["reason"]
      assert_match(/agent :dev \(claude\): the mux never saw it as an agent/, ended["payload"]["message"])
      assert_match(/limits turn_timeout:/, ended["payload"]["message"])
      refute_includes types(events), "turn.started"
    end
  end

  # Multiplexers 05 (D24): the hint comes from the adapter, so herdr's text
  # is unchanged and a mux without one adds none.
  def test_an_unseen_agents_hint_is_the_adapters
    unseen = { "status_after_launch" => "unknown", "on_prompt" => [[{ "wait" => 100 }]] }
    play(unseen) do |_at, events|
      message = events.last["payload"]["message"]
      assert_includes message, "so wf cannot tell when its turn ends. To run it anyway"
      refute_includes message, "herdr"
    end
    herdr = Wf::Adapters::Herdr.new(env: {}, invocation_dir: "/").unseen_hint
    assert_equal "herdr: check `herdr integration status`", herdr
    play(unseen.merge("unseen_hint" => herdr)) do |_at, events|
      assert_includes events.last["payload"]["message"],
                      "so wf cannot tell when its turn ends (herdr: check `herdr integration status`). To run it anyway"
    end
    assert_nil Wf::Adapter.new.unseen_hint
  end

  # A long launch command is cut short in the message; the advice never is.
  def test_an_unseen_agent_with_a_long_launch_command_keeps_the_advice
    long = "claude #{"--flag-#{"x" * 20} " * 8}".strip
    assert_operator long.length, :>, 190
    wf = HELLO.sub(%(launch: "claude"), %(launch: #{long.inspect}))
    play({ "status_after_launch" => "unknown", "on_prompt" => [[{ "wait" => 100 }]] }, workflow: wf) do |_at, events|
      message = events.last["payload"]["message"]
      assert_equal "agent_unseen", events.last["payload"]["reason"]
      assert_match(/agent :dev \(claude --flag-x+.*…\)/, message)
      refute_includes message, long
      assert message.end_with?("set limits turn_timeout: or step :build, turn_timeout:"), message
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
      assert_equal %w[PATH WF_DAEMON_CHILD WF_DAEMON_RUN WF_ROLE WF_RUN WF_STATE_DIR WF_WORKTREE], env.keys.sort
      assert_nil env["WF_DAEMON_RUN"], "the id the daemon handed this run is not the agent's"
      assert_nil env["WF_DAEMON_CHILD"], "a wf run the agent starts is a terminal's, not the daemon's child"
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

  # Cycle multiplexers 02 (D15): the run records its mux, and names its
  # windows in neutral words.
  def test_a_new_run_records_its_mux_and_neutral_session_ids
    done = { "on_prompt" => [turn_with({ "post" => { "exit" => "done", "text" => "ok" } })] }
    play(done) do |_at, events|
      assert_equal({ "kind" => "herdr" }, events.first["payload"]["mux"])
      opened = events.find { |e| e["type"] == "session.opened" }["payload"]
      assert_equal ["herdr", "fake-tab-1", "fake-pane-1"], opened.values_at("mux", "window_id", "pane_id")
      refute opened.key?("tab_id")
    end
    play(done, workflow: %(mux :tmux, socket: "work"\n#{HELLO})) do |_at, events|
      assert_equal({ "kind" => "tmux", "socket" => "work" }, events.first["payload"]["mux"])
      assert_equal "tmux", events.find { |e| e["type"] == "session.opened" }["payload"]["mux"]
    end
    play(done, workflow: %(mux :tmux\n#{HELLO})) do |_at, events|
      assert_equal({ "kind" => "tmux", "socket" => nil }, events.first["payload"]["mux"])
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
                   opened.map { |o| o.values_at("role", "command", "cwd", "window_id") }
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

  def test_earlier_steps_include_a_script_result_and_send_long_text_to_its_file
    wf = <<~RUBY
      agent :dev,      launch: "claude"
      agent :reviewer, launch: "claude"
      script :yes,     run: "yes | head -c 3000"

      workflow :fix do
        step :build,  by: :dev,      prompt: "Implement the request."
        step :verify, by: :yes
        step :review, by: :reviewer, prompt: "Review."
      end
    RUBY
    script = { "roles" => {
      "dev" => { "on_prompt" => [turn_with({ "post" => { "exit" => "done", "text" => "built" } })] },
      "reviewer" => { "on_prompt" => [turn_with({ "post" => { "exit" => "done", "text" => "ok" } })] }
    } }
    play(script, workflow: wf) do |at, _events|
      prompt = at.adapter.prompts.last[:text]
      assert_operator prompt.index("### build (done)\nbuilt"), :<, prompt.index("### verify (done,")
      sha = at.events.select { |e| e["type"] == "step.reported" }[1]["payload"]["text_ref"]
      assert_includes prompt, "### verify (done, 2999 characters; read the file)"
      assert_includes prompt, "[wf: 2999 characters in all; read the whole result: #{at.store.blob_path(sha)}]"
      assert_operator prompt.length, :<, 1600
    end
  end

  # The repo's own dogfood workflow (AUTO-DELIVER.md), with stub scripts: a
  # review asking for changes and a failing test run each go back to build;
  # deliver runs once, only after an approving review and passing tests.
  def test_dogfood_workflow_delivers_only_after_approval_and_passing_tests
    workflow = File.read(File.expand_path("../workflow.rb", __dir__))
    files = {
      # Fails on its first run, passes after.
      "bin/test" => "#!/bin/sh\nf=\"$WF_STATE_DIR/test-runs\"\necho x >> \"$f\"\n" \
                    "[ \"$(wc -l < \"$f\")\" -gt 1 ] && { echo pass; exit 0; }\necho '1 failure'; exit 1\n",
      "bin/deliver" => "#!/bin/sh\necho delivered\n"
    }
    build = ->(text) { turn_with({ "post" => { "exit" => "done", "text" => text } }) }
    review = ->(exit, text) { turn_with({ "post" => { "exit" => exit, "text" => text } }) }
    script = { "roles" => {
      "dev" => { "on_prompt" => [build["v1"], build["v2"], build["v3"]] },
      "reviewer" => { "on_prompt" => [review["changes", "rename it"], review["approve", "ok"], review["approve", "ok"]] }
    } }
    play(script, workflow: workflow, files: files) do |at, events|
      entered = events.select { |e| e["type"] == "step.entered" }.map { |e| e["payload"].values_at("to", "trigger") }
      assert_equal [%w[build start], %w[review done], %w[build changes], %w[review done], %w[verify approve],
                    %w[build failed], %w[review done], %w[verify approve], %w[deliver done], %w[done done]], entered
      assert_equal 1, events.count { |e| e["type"] == "script.started" && e["payload"]["step"] == "deliver" }
      assert_equal({ "cause" => "done", "rc" => 0 }, events.last["payload"])
      assert_includes at.adapter.prompts.find { |p| p[:role] == "reviewer" }[:text], "exit=approve"
      # shows: (prompt-shaping 04): review sees its build only; build sees
      # only what sent it back, and nothing on the first round.
      builds = at.adapter.prompts.select { |p| p[:role] == "dev" }.map { |p| p[:text] }
      reviews = at.adapter.prompts.select { |p| p[:role] == "reviewer" }.map { |p| p[:text] }
      refute_includes builds[0], "Earlier steps"
      assert_includes builds[1], "rename it"
      refute_includes builds[1], "v1"
      assert_includes builds[2], "1 failure"
      refute_includes builds[2], "rename it"
      reviews.each_with_index do |r, i|
        assert_includes r, "Earlier steps (chosen for this step)"
        assert_includes r, "v#{i + 1}"
        refute_includes r, "1 failure"
      end
    end
  end

  # The dogfood loop caps itself: a reviewer that never approves gets 3
  # rounds, then the workflow halts before a 4th build, and nothing delivers.
  def test_dogfood_workflow_halts_after_three_rounds_without_delivery
    workflow = File.read(File.expand_path("../workflow.rb", __dir__))
    files = { "bin/test" => "#!/bin/sh\necho pass\n", "bin/deliver" => "#!/bin/sh\necho delivered\n" }
    build = turn_with({ "post" => { "exit" => "done", "text" => "built" } })
    changes = turn_with({ "post" => { "exit" => "changes", "text" => "again" } })
    script = { "roles" => { "dev" => { "on_prompt" => [build] * 3 },
                            "reviewer" => { "on_prompt" => [changes] * 3 } } }
    play(script, workflow: workflow, files: files) do |_at, events|
      entered = events.select { |e| e["type"] == "step.entered" }.map { |e| e["payload"]["to"] }
      assert_equal %w[build review] * 3, entered
      refute(events.any? { |e| e["type"] == "script.started" && e["payload"]["step"] == "deliver" })
      assert_equal({ "cause" => "blocked", "reason" => "halted",
                     "message" => "3 rounds without delivery; over to the owner", "rc" => 1 }, events.last["payload"])
    end
  end

  # The dogfood review is the pre-check with the reviewer as its fallback
  # (cycle hardening-and-promotion 04): a Markdown-only change is approved
  # without the reviewer; a code change goes to the reviewer with the
  # pre-check's note.
  def test_dogfood_review_is_the_precheck_then_the_reviewer
    workflow = File.read(File.expand_path("../workflow.rb", __dir__))
    files = { "bin/test" => "#!/bin/sh\necho pass\n", "bin/deliver" => "#!/bin/sh\necho delivered\n",
              "bin/review-precheck" => File.read(File.expand_path("../bin/review-precheck", __dir__)) }
    docs = turn_with({ "write" => { "path" => "NOTES.md", "text" => "a note\n" } }, { "commit" => "a note" },
                     { "post" => { "exit" => "done", "text" => "noted" } })
    play({ "roles" => { "dev" => { "on_prompt" => [docs] } } }, workflow: workflow, files: files) do |at, events|
      assert_equal 0, at.rc
      review = events.find { |e| e["type"] == "step.reported" && e["payload"]["step"] == "review" }
      assert_equal %w[runner approve], [review["author"], review["payload"]["exit"]]
      assert_empty at.adapter.launches.select { |l| l[:env]["WF_ROLE"] == "reviewer" }
      assert_equal "script precheck", Wf::Views::Run.build(at.store, run: "r-0001", now: Time.now).steps[1].by
    end

    code = turn_with({ "write" => { "path" => "app.rb", "text" => "puts 1\n" } }, { "commit" => "app" },
                     { "post" => { "exit" => "done", "text" => "built" } })
    approve = turn_with({ "post" => { "exit" => "approve", "text" => "ok" } })
    play({ "roles" => { "dev" => { "on_prompt" => [code] }, "reviewer" => { "on_prompt" => [approve] } } },
         workflow: workflow, files: files) do |at, _events|
      assert_equal 0, at.rc
      prompt = at.adapter.prompts.find { |p| p[:role] == "reviewer" }[:text]
      assert_includes prompt, "Review the change for correctness."
      assert_includes prompt, "bin/review-precheck looked first and handed this step to you:\nThe change is not only Markdown: app.rb."
      assert_equal "reviewer, after precheck escalated", Wf::Views::Run.build(at.store, run: "r-0001", now: Time.now).steps[1].by
    end
  end

  # The same workflow.rb's gated path: after an approving review and passing
  # tests, the owner's changes goes back to build, and only the owner's
  # approve delivers.
  def test_gated_dogfood_workflow_delivers_only_after_the_owner_approves
    workflow = File.read(File.expand_path("../workflow.rb", __dir__))
    files = { "bin/test" => "#!/bin/sh\necho pass\n", "bin/deliver" => "#!/bin/sh\necho delivered\n" }
    done = ->(text) { turn_with({ "post" => { "exit" => "done", "text" => text } }) }
    approve = turn_with({ "post" => { "exit" => "approve", "text" => "ok" } })
    script = {
      "run" => { "workflow" => "gated", "request" => "do it" },
      "roles" => { "dev" => { "on_prompt" => [done["v1"], done["v2"]] },
                   "reviewer" => { "on_prompt" => [approve, approve] } },
      "owner" => { "on_turn" => [[{ "post" => { "as" => "owner", "exit" => "changes", "text" => "rename it" } }],
                                 [{ "post" => { "as" => "owner", "exit" => "approve", "text" => "ship it" } }]] }
    }
    play(script, workflow: workflow, files: files) do |_at, events|
      entered = events.select { |e| e["type"] == "step.entered" }.map { |e| e["payload"].values_at("to", "trigger") }
      assert_equal [%w[build start], %w[review done], %w[verify approve], %w[approve done], %w[build changes],
                    %w[review done], %w[verify approve], %w[approve done], %w[deliver approve], %w[done done]], entered
      marks = events.select { |e| e["type"] == "step.entered" }.first(5).map { |e| e["payload"].values_at("to", "script") }
      assert_equal [["build", false], ["review", true], ["verify", true], ["approve", false], ["build", false]], marks
      refute events.select { |e| e["type"] == "step.entered" }.last["payload"].key?("script")
      assert_equal %w[owner owner], events.select { |e| e["type"] == "step.reported" && e["payload"]["step"] == "approve" }
                                          .map { |e| e["author"] }
      assert_equal({ "cause" => "done", "rc" => 0 }, events.last["payload"])
    end
  end

  # The start-up line says how to move a terminal's run to the daemon (cycle
  # detach 07); a daemon child's log keeps the plain line.
  DONE_TURN = { "on_prompt" => [[{ "status" => "busy" }, { "post" => { "exit" => "done", "text" => "ok" } },
                                 { "status" => "idle" }]] }.freeze

  def run_hello(script, terminal:, key: false)
    with_tmp do |tmp|
      dir = File.join(tmp, "at")
      FileUtils.mkdir_p(dir)
      File.write(File.join(dir, "workflow.rb"), HELLO)
      File.write(File.join(dir, "script.yml"),
                 JSON.parse(JSON.generate({ "run" => { "workflow" => "fix", "request" => "do it" } }.merge(script))).to_yaml)
      work = File.join(tmp, "work")
      FileUtils.mkdir_p(work)
      yield AcceptanceRun.new(dir, work).call { |a|
        a.terminal = terminal
        a.key = key
      }
    end
  end

  def test_a_terminal_start_says_how_to_detach_the_run
    run_hello(DONE_TURN, terminal: true, key: true) do |at|
      assert_equal 0, at.rc
      assert_includes at.log.string, "wf: r-0001 started (fix); wf detach r-0001 or Ctrl-\\ moves it to the daemon\n"
      refute_includes at.log.string, "started: workflow"
    end
  end

  def test_a_daemon_childs_start_keeps_the_plain_line
    run_hello(DONE_TURN, terminal: false) do |at|
      assert_equal 0, at.rc
      assert_includes at.log.string, "wf: run r-0001 started: workflow fix\n"
      refute_includes at.log.string, "wf detach"
    end
  end

  def test_a_terminal_resume_says_how_to_detach_the_run_at_the_end_of_its_resumed_line
    run_hello(DONE_TURN.merge("stop_after" => { "type" => "turn.started" }), terminal: true, key: true) do |at|
      assert_equal 0, at.rc
      assert_match(/^wf: run r-0001 resumed: workflow fix, [^\n]*; wf detach r-0001 or Ctrl-\\ moves it to the daemon\n/, at.log.string)
    end
  end

  # A terminal runner whose stdin is no tty does not trap Ctrl-\.
  def test_without_the_key_neither_line_names_it
    run_hello(DONE_TURN, terminal: true) do |at|
      assert_includes at.log.string, "wf: r-0001 started (fix); wf detach r-0001 moves it to the daemon\n"
    end
    run_hello(DONE_TURN.merge("stop_after" => { "type" => "turn.started" }), terminal: true) do |at|
      assert_match(/^wf: run r-0001 resumed: workflow fix, [^\n]*; wf detach r-0001 moves it to the daemon\n/, at.log.string)
    end
  end

  def test_a_daemon_childs_resume_says_nothing_of_detach
    run_hello(DONE_TURN.merge("stop_after" => { "type" => "turn.started" }), terminal: false) do |at|
      assert_equal 0, at.rc
      assert_includes at.log.string, "wf: run r-0001 resumed: workflow fix"
      refute_includes at.log.string, "wf detach"
    end
  end
end
