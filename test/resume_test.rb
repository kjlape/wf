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

  # Cycle resume 02: an agent's open turn is adopted, not sent again.

  def turn(exit_name, text)
    [{ "status" => "busy" }, { "post" => { "exit" => exit_name, "text" => text } }, { "status" => "idle" }]
  end

  def roles(dev:, reviewer: [turn("done", "fine")])
    { "dev" => { "status_after_launch" => "idle", "on_prompt" => dev },
      "reviewer" => { "status_after_launch" => "idle", "on_prompt" => reviewer } }
  end

  def resumed_with(stop_after, roles:, stale_ticks: 0, before: nil, workflow: WORKFLOW)
    with_tmp do |tmp|
      dir = File.join(tmp, "at")
      FileUtils.mkdir_p(dir)
      File.write(File.join(dir, "workflow.rb"), workflow)
      File.write(File.join(dir, "script.yml"),
                 { "run" => { "workflow" => "fix", "request" => "do it" }, "stop_after" => stop_after,
                   "stale_ticks" => stale_ticks, "roles" => roles }.to_yaml)
      work = File.join(tmp, "work")
      FileUtils.mkdir_p(work)
      at = AcceptanceRun.new(dir, work).call { |a| a.before_resume = before }
      yield at, at.events
    end
  end

  BUSY_DEV = { "type" => "agent.signaled", "role" => "dev", "signal" => "busy" }.freeze

  def test_an_idle_agent_with_nothing_accepted_gets_the_ordinary_reminder
    resumed_with(BUSY_DEV, stale_ticks: 2, roles: roles(dev: [turn("done", "too late"), turn("done", "built")])) do |at, events|
      assert_equal 0, at.rc
      refute_equal [0], at.adapter.post_results.first(1), "the post while stale is refused"
      sessions = events.select { |e| e["type"] == "session.opened" }
      assert_equal [["dev", "fake-tab-1", false], ["dev", "fake-tab-1", true], ["reviewer", "fake-tab-2", false]],
                   sessions.map { |e| e["payload"].values_at("role", "window_id", "adopted") }
      turns = events.select { |e| e["type"] == "turn.started" && e["payload"]["role"] == "dev" }
      assert_equal [1, 2], turns.map { |e| e["payload"]["turn"] }
      ended = events.select { |e| e["type"] == "turn.ended" && e["payload"]["role"] == "dev" }
      assert_equal %w[no_result reported], ended.map { |e| e["payload"]["outcome"] }
      assert_equal 2, at.adapter.prompts.count { |p| p[:role] == "dev" }
      assert_match(/wf done/, at.adapter.prompts.find { |p| p[:role] == "dev" }[:text])
    end
  end

  # daemon 14: herdr restores an agent after a reboot without the env its tab
  # was opened with, so wf's commands to an adopted agent spell the run's.
  # Cycle multiplexers 02: a log written before the cycle (tab_id, no mux)
  # still resumes; its open tab is adopted by window, and the copy is new-style.
  def test_an_old_logs_open_tab_is_adopted_and_recorded_in_neutral_words
    with_tmp do |tmp|
      root = old_herdr_log(tmp)
      clock = Wf::FakeClock.new
      store = Wf::Store.new(root, clock: clock)
      run = "r-old-stopped"
      source = store.blob(store.events(run).first.dig("payload", "digest"))
      definition, = trusted_definition(tmp, source)
      agent = { "WF_STATE_DIR" => root, "WF_RUN" => run, "WF_ROLE" => "dev", "PATH" => ENV.fetch("PATH") }
      post = lambda do |env, exit_name, text|
        Wf::WritePath.new(env: env, clock: clock).call(["step.reported", "exit=#{exit_name}", text], out: StringIO.new, err: StringIO.new)
      end
      script = { "open_tabs" => [{ "tab" => "fake-tab-1", "pane" => "fake-pane-1", "status" => "busy", "env" => agent,
                                   "queue" => [{ "post" => { "exit" => "done", "text" => "built" } }, { "status" => "idle" }] }],
                 "roles" => { "reviewer" => REVIEWER } }
      adapter = Wf::Adapters::Fake.new(script, clock: clock, post: post)
      runner = Wf::Runner.new(store: store, definition: definition, workflow: definition.workflow("fix"), adapter: adapter,
                              clock: clock, invocation_dir: tmp, wf_bin_dir: Wf::CLI::BIN_DIR,
                              env: { "PATH" => ENV.fetch("PATH") }, log: (log = StringIO.new))
      assert_equal 0, store.hold_run(run) { runner.resume(run: run) }, log.string
      opened = store.events(run).select { |e| e["type"] == "session.opened" }.map { |e| e["payload"] }
      assert_equal [[nil, "fake-tab-1", nil, false], ["herdr", nil, "fake-tab-1", true], ["herdr", nil, "fake-tab-2", false]],
                   opened.map { |o| o.values_at("mux", "tab_id", "window_id", "adopted") }
      assert_equal 1, adapter.launches.size, "dev's tab was adopted, only the reviewer's launched"
    end
  end

  def test_the_reminder_to_an_adopted_agent_carries_the_runs_environment
    resumed_with(BUSY_DEV, stale_ticks: 2, roles: roles(dev: [turn("done", "too late"), turn("done", "built")])) do |at, events|
      assert_equal 0, at.rc
      first, reminder = at.adapter.prompts.select { |p| p[:role] == "dev" }.map { |p| p[:text] }
      run = events.first["run"]
      assert_match(%r{env WF_STATE_DIR=\S+ WF_RUN=#{run} WF_ROLE=dev \S*wf done "<summary>"}, reminder)
      refute_includes first, "WF_RUN=", "a tab wf opened itself has the env"
    end
  end

  # Nor $WF_BASE nor $WF_RUN in a shell herdr restored: a later turn in the
  # adopted tab spells the base commit and the run instead.
  def test_a_later_turn_to_an_adopted_agent_spells_the_base_and_the_run
    workflow = <<~RUBY
      worktree
      agent :dev, launch: "claude"
      agent :reviewer, launch: "claude"

      workflow :fix do
        step :build, by: :dev, prompt: "Implement the request."
        r = step :review, by: :reviewer, prompt: "Review the change."
        step :polish, by: :dev, prompt: "Polish.", shows: [r]
        step :check, by: :reviewer, prompt: "Check it."
        step :tidy, by: :dev, prompt: "Tidy."
      end
    RUBY
    dev = [turn("done", "too late"), turn("done", "built"), turn("done", "polished"), turn("done", "tidied")]
    reviewer = [turn("done", "fine"), turn("done", "checked")]
    resumed_with(BUSY_DEV, stale_ticks: 2, roles: roles(dev: dev, reviewer: reviewer), workflow: workflow) do |at, events|
      assert_equal 0, at.rc, at.log.string
      run = events.first["run"]
      base = events.find { |e| e["type"] == "worktree.created" }["payload"]["head"]
      polish, tidy = at.adapter.prompts.select { |p| p[:role] == "dev" }.last(2).map { |p| p[:text] }
      assert_includes polish, "The run started from commit #{base}; `git diff #{base}` shows the run's changes so far."
      assert_match(/WF_RUN=#{run} WF_ROLE=dev \S*wf show #{run} lists them all/, tidy)
      [polish, tidy].each { |text| refute_match(/\$WF_/, text) }
    end
  end

  def test_a_report_accepted_before_the_stop_is_taken_without_a_new_turn
    resumed({ "type" => "step.reported", "step" => "build" }) do |at, events|
      assert_equal 0, at.rc
      assert_equal 1, events.count { |e| e["type"] == "turn.started" && e["payload"]["role"] == "dev" }
    end
  end

  def test_a_gone_tab_is_opened_again_with_the_whole_history
    kill = ->(a) { a.adapter.close(Wf::Adapter::Handle.new("fake-tab-1", "fake-pane-1")) }
    roles = roles(dev: [turn("done", "never"), turn("done", "built")])
    resumed_with(BUSY_DEV, roles: roles, before: kill) do |at, events|
      assert_equal 0, at.rc
      sessions = events.select { |e| e["type"] == "session.opened" && e["payload"]["role"] == "dev" }
      assert_equal [["fake-tab-1", false], ["fake-tab-2", false]], sessions.map { |e| e["payload"].values_at("window_id", "adopted") }
      lost = events.find { |e| e["type"] == "turn.ended" && e["payload"]["outcome"] == "error" }
      assert_equal [1, "tab lost while no runner ran"], lost["payload"].values_at("turn", "message")
      turns = events.select { |e| e["type"] == "turn.started" && e["payload"]["role"] == "dev" }
      assert_equal [1, 2], turns.map { |e| e["payload"]["turn"] }
      assert_match(/Implement the request/, at.adapter.prompts.select { |p| p[:role] == "dev" }.last[:text])
      assert_equal "done", events.last["payload"]["cause"]
    end
  end

  # daemon 04: after a reboot herdr shows the tab's shell for a few seconds
  # before the agent is back. The resume waits for it instead of opening a
  # second tab, and replaces a tab whose agent never comes back.
  def restoring(polls) = ->(a) { a.adapter.restoring("fake-tab-1", polls) }

  def test_a_tab_whose_agent_is_being_restored_is_adopted_once_it_is_back
    roles = roles(dev: [turn("done", "never"), turn("done", "built")])
    resumed_with(BUSY_DEV, roles: roles, before: restoring(3)) do |at, events|
      assert_equal 0, at.rc
      sessions = events.select { |e| e["type"] == "session.opened" && e["payload"]["role"] == "dev" }
      assert_equal [["fake-tab-1", false], ["fake-tab-1", true]], sessions.map { |e| e["payload"].values_at("window_id", "adopted") }
      assert_equal 1, at.adapter.launches.count { |l| l[:env]["WF_ROLE"] == "dev" }, "one dev launch in all"
      assert_equal "done", events.last["payload"]["cause"]
    end
  end

  def test_a_tab_whose_agent_never_comes_back_is_replaced_after_the_grace
    roles = roles(dev: [turn("done", "never"), turn("done", "built")])
    resumed_with(BUSY_DEV, roles: roles, before: restoring(1000)) do |at, events|
      assert_equal 0, at.rc
      sessions = events.select { |e| e["type"] == "session.opened" && e["payload"]["role"] == "dev" }
      assert_equal [["fake-tab-1", false], ["fake-tab-2", false]], sessions.map { |e| e["payload"].values_at("window_id", "adopted") }
    end
  end

  def test_a_gone_tab_does_not_count_against_no_result_retries
    kill = ->(a) { a.adapter.close(Wf::Adapter::Handle.new("fake-tab-1", "fake-pane-1")) }
    wf = WORKFLOW.sub("workflow :fix do\n", "workflow :fix do\n  limits no_result_retries: 0\n")
    with_tmp do |tmp|
      dir = File.join(tmp, "at")
      FileUtils.mkdir_p(dir)
      File.write(File.join(dir, "workflow.rb"), wf)
      File.write(File.join(dir, "script.yml"),
                 { "run" => { "workflow" => "fix", "request" => "do it" }, "stop_after" => BUSY_DEV,
                   "roles" => roles(dev: [turn("done", "never"), [{ "status" => "busy" }, { "status" => "idle" }]]) }.to_yaml)
      work = File.join(tmp, "w")
      FileUtils.mkdir_p(work)
      at = AcceptanceRun.new(dir, work).call { |a| a.before_resume = kill }
      # The new tab's first turn is turn 2, and with no retries allowed it
      # ends no_result after that one turn, not before it.
      assert_equal 1, at.rc
      assert_equal 2, at.events.count { |e| e["type"] == "turn.started" }
      assert_equal "no_result", at.events.last["payload"]["reason"]
    end
  end

  def test_the_reviewers_later_turn_shows_only_what_is_new_to_it
    resumed_with(BUSY_DEV, stale_ticks: 2, roles: roles(dev: [turn("done", "late"), turn("done", "built")])) do |at, events|
      assert_equal 0, at.rc
      review = at.adapter.prompts.find { |p| p[:role] == "reviewer" }[:text]
      assert_includes review, "### build (done)"
      assert_includes review, "built"
      assert_equal 1, events.count { |e| e["type"] == "session.opened" && e["payload"]["role"] == "reviewer" }
    end
  end

  # Cycle resume 03: open script and owner steps, and an open question.
  def custom(workflow, script, files: {})
    with_tmp do |tmp|
      dir = File.join(tmp, "at")
      FileUtils.mkdir_p(dir)
      File.write(File.join(dir, "workflow.rb"), workflow)
      files.each do |path, text|
        FileUtils.mkdir_p(File.dirname(File.join(dir, path)))
        File.write(File.join(dir, path), text)
        File.chmod(0o755, File.join(dir, path)) if path.start_with?("bin/")
      end
      File.write(File.join(dir, "script.yml"), { "run" => { "workflow" => "fix", "request" => "do it" } }.merge(script).to_yaml)
      work = File.join(tmp, "work")
      FileUtils.mkdir_p(work)
      at = AcceptanceRun.new(dir, work).call { |a| yield(a) if block_given? }
      [at, at.events]
    end
  end

  SCRIPT_WF = <<~RUBY
    agent :dev, launch: "claude"
    script :tests, run: "bin/test"

    workflow :fix do
      step :build, by: :dev, prompt: "Implement the request."
      step :verify, by: :tests
    end
  RUBY
  OK_TEST = "#!/bin/sh\necho ok\n"

  def test_a_script_that_was_running_runs_again_once_more
    at, events = custom(SCRIPT_WF, { "stop_after" => { "type" => "script.started" }, "roles" => roles(dev: [turn("done", "built")]) },
                        files: { "bin/test" => OK_TEST })
    assert_equal 0, at.rc
    assert_equal 2, events.count { |e| e["type"] == "script.started" }
    assert_equal 1, events.count { |e| e["type"] == "script.ended" }
    assert_equal 1, events.count { |e| e["type"] == "step.reported" && e["payload"]["step"] == "verify" }
    assert_equal 1, events.count { |e| e["type"] == "script.pinned" }
    assert_equal 1, events.count { |e| e["type"] == "turn.started" }
  end

  def test_a_script_that_ended_without_its_report_runs_again
    at, events = custom(SCRIPT_WF, { "stop_after" => { "type" => "script.ended" }, "roles" => roles(dev: [turn("done", "built")]) },
                        files: { "bin/test" => OK_TEST })
    assert_equal 0, at.rc
    assert_equal 2, events.count { |e| e["type"] == "script.started" }
    assert_equal 1, events.count { |e| e["type"] == "step.reported" && e["payload"]["step"] == "verify" }
  end

  def test_the_recorded_pins_apply_to_the_script_that_runs_again
    edit = ->(a) { File.write(File.join(a.tmp, "bin", "test"), "#!/bin/sh\necho edited\n") }
    at, events = custom(SCRIPT_WF, { "stop_after" => { "type" => "script.started" }, "roles" => roles(dev: [turn("done", "built")]) },
                        files: { "bin/test" => OK_TEST }) { |a| a.before_resume = edit }
    assert_equal 1, at.rc
    assert_equal 1, events.count { |e| e["type"] == "script.started" }
    refused = events.find { |e| e["type"] == "script.refused" }
    assert_equal "bin/test", refused["payload"]["changed"].first["path"]
    assert_equal "escalate", events.select { |e| e["type"] == "step.reported" }.last["payload"]["exit"]
  end

  OWNER_WF = <<~RUBY
    agent :dev, launch: "claude"
    human :owner

    workflow :fix do
      step :build, by: :dev, prompt: "Implement the request."
      step :approve, by: :owner, prompt: "Ship it?", exits: [:approve, :changes]
    end
  RUBY

  def test_an_owner_step_that_was_waiting_goes_on_waiting_without_a_second_prompt
    owner = { "on_turn" => [[{ "wait" => 1 }, { "post" => { "as" => "owner", "exit" => "approve", "text" => "Ship it." } }]] }
    at, events = custom(OWNER_WF, { "stop_after" => { "type" => "turn.started", "role" => "owner" },
                                    "roles" => roles(dev: [turn("done", "built")]), "owner" => owner,
                                    "expect_answer_results" => [0] })
    assert_equal 0, at.rc
    assert_equal 1, events.count { |e| e["type"] == "turn.started" && e["payload"]["role"] == "owner" }
    assert_equal "approve", events.select { |e| e["type"] == "step.reported" }.last["payload"]["exit"]
    assert_equal "done", events.last["payload"]["cause"]
    assert_equal [0], at.owner.results
  end

  def test_an_answer_given_while_stale_is_refused_and_the_owner_answers_again_after_the_resume
    # The first answer plays while no runner holds the run (stale_ticks) and is
    # refused; the second entry answers once the resumed run waits again.
    owner = { "on_turn" => [[{ "post" => { "as" => "owner", "exit" => "approve", "text" => "Too late." } },
                             { "wait" => 1 }, { "post" => { "as" => "owner", "exit" => "approve", "text" => "Ship it." } }]] }
    at, events = custom(OWNER_WF, { "stop_after" => { "type" => "turn.started", "role" => "owner" }, "stale_ticks" => 2,
                                    "roles" => roles(dev: [turn("done", "built")]), "owner" => owner })
    assert_equal 0, at.rc
    assert_equal 2, at.owner.results.size
    refute_equal 0, at.owner.results.first
    assert_equal 0, at.owner.results.last
    assert_equal "approve", events.select { |e| e["type"] == "step.reported" }.last["payload"]["exit"]
  end

  def test_an_open_question_is_delivered_once_after_the_resume
    wf = "human :owner\n#{WORKFLOW}".sub("agent :reviewer, launch: \"claude\"\n", "").sub(/  step :review.*\n/, "")
    ask = [{ "status" => "busy" }, { "ask" => { "text" => "Tabs or spaces?" } }, { "status" => "idle" }]
    owner = { "on_question" => [[{ "wait" => 2 }, { "reply" => { "text" => "Spaces." } }]] }
    at, events = custom(wf, { "stop_after" => { "type" => "question.asked" }, "owner" => owner,
                              "roles" => roles(dev: [ask, turn("done", "Used spaces.")]) })
    assert_equal 0, at.rc
    assert_equal 1, events.count { |e| e["type"] == "question.delivered" }
    assert_equal 1, events.count { |e| e["type"] == "turn.started" && e["payload"]["role"] == "dev" && e["payload"]["turn"] == 1 }
    assert_equal "done", events.last["payload"]["cause"]
  end
  # Cycle daemon 08: a resume the daemon's recovery started records what it
  # found before run.started{cause: resume}.
  def recovered(events) = events.select { |e| e["type"] == "run.recovered" }

  def assert_recovered(events, step:, kind:, rerun:)
    rec = recovered(events)
    assert_equal 1, rec.size, types(events).join(" ")
    i = events.index(rec.first)
    assert_equal ["run.started", "resume"], [events[i + 1]["type"], events[i + 1]["payload"]["cause"]]
    assert_equal({ "by" => "daemon", "step" => step, "kind" => kind, "rerun" => rerun, "last_event_at" => events[i - 1]["ts"] },
                 rec.first["payload"])
  end

  ONLY_SCRIPTS_WF = <<~RUBY
    script :tests, run: "bin/test"

    workflow :fix do
      step :verify, by: :tests
    end
  RUBY

  # A workflow with no agent needs no mux on resume, so a run recovered
  # while herdr is down still carries on (cycle daemon 08 review).
  def test_a_workflow_without_agents_resumes_without_binding_the_mux
    unbindable = lambda do |a|
      def (a.adapter).bind! = raise(Wf::Adapter::Error, "herdr: no server is running (start herdr first)")
    end
    at, events = custom(ONLY_SCRIPTS_WF, { "stop_after" => { "type" => "script.started" } },
                        files: { "bin/test" => OK_TEST }) { |a| a.before_resume = unbindable }
    assert_equal 0, at.rc, at.log.string
    assert_equal "done", events.last["payload"]["cause"]
  end

  def recovering = ->(a) { a.recover = true }

  def test_a_recovered_open_script_step_that_was_running_is_rerun
    at, events = custom(SCRIPT_WF, { "stop_after" => { "type" => "script.started" }, "roles" => roles(dev: [turn("done", "built")]) },
                        files: { "bin/test" => OK_TEST }, &recovering)
    assert_equal 0, at.rc
    assert_recovered(events, step: "verify", kind: "script", rerun: true)
    assert_equal 2, events.count { |e| e["type"] == "script.started" }
  end

  def test_a_recovered_script_step_that_ended_without_its_report_is_not_a_rerun
    _at, events = custom(SCRIPT_WF, { "stop_after" => { "type" => "script.ended" }, "roles" => roles(dev: [turn("done", "built")]) },
                         files: { "bin/test" => OK_TEST }, &recovering)
    assert_recovered(events, step: "verify", kind: "script", rerun: false)
  end

  def test_a_recovered_agent_turn
    roles = roles(dev: [turn("done", "never"), turn("done", "built")])
    at, events = custom(WORKFLOW, { "stop_after" => BUSY_DEV, "roles" => roles }, &recovering)
    assert_equal 0, at.rc
    assert_recovered(events, step: "build", kind: "agent", rerun: false)
  end

  def test_a_recovered_owner_step
    owner = { "on_turn" => [[{ "wait" => 1 }, { "post" => { "as" => "owner", "exit" => "approve", "text" => "Ship it." } }]] }
    at, events = custom(OWNER_WF, { "stop_after" => { "type" => "turn.started", "role" => "owner" },
                                    "roles" => roles(dev: [turn("done", "built")]), "owner" => owner }, &recovering)
    assert_equal 0, at.rc
    assert_recovered(events, step: "approve", kind: "owner", rerun: false)
  end

  def test_a_run_recovered_before_its_first_step_names_no_step
    at, events = custom(WORKFLOW, { "stop_after" => { "type" => "run.started" }, "roles" => roles(dev: [turn("done", "built")]) },
                        &recovering)
    assert_equal 0, at.rc
    assert_recovered(events, step: nil, kind: nil, rerun: false)
  end

  def test_an_ordinary_resume_records_no_recovery
    _at, events = custom(SCRIPT_WF, { "stop_after" => { "type" => "script.started" }, "roles" => roles(dev: [turn("done", "built")]) },
                         files: { "bin/test" => OK_TEST })
    assert_empty recovered(events)
  end
end
