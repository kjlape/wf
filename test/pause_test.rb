# frozen_string_literal: true

require "test_helper"
require "support/acceptance"

# Cycle daemon 06: with a stop requested, a run finishes its step, records
# run.paused and exits 75; wf resume carries it on (overview D4, D5, D12).
# The stop flag lives under the test's own XDG_STATE_HOME, never the owner's.
class PauseTest < Minitest::Test
  include WfTestHelpers

  RUN = AcceptanceRun::RUN

  def done(text = "ok") = { "post" => { "exit" => "done", "text" => text } }
  def turn_with(*actions) = [{ "status" => "busy" }, *actions, { "status" => "idle" }]
  def roles(**by) = by.to_h { |k, v| [k.to_s, { "status_after_launch" => "idle", "on_prompt" => v }] }

  def flag_for(work, clock: Wf::FakeClock.new, boot_id: "boot-a")
    Wf::Daemon::StopFlag.new({ "XDG_STATE_HOME" => File.join(work, "state") }, boot_id: boot_id, clock: clock)
  end

  # Runs workflow with the fake adapter; stop_when: a block given the run's
  # events that says when to request the stop (on a clock tick). Yields the
  # acceptance run and its flag after the run returns.
  def run_with_stop(workflow, script, files: {}, why: "kernel update", stop_when: nil, flag_boot: "boot-a")
    with_tmp do |tmp|
      dir = File.join(tmp, "at")
      FileUtils.mkdir_p(dir)
      File.write(File.join(dir, "workflow.rb"), workflow)
      files.each do |path, text|
        FileUtils.mkdir_p(File.dirname(File.join(dir, path)))
        File.write(File.join(dir, path), text)
        File.chmod(0o755, File.join(dir, path)) if path.start_with?("bin/")
      end
      File.write(File.join(dir, "script.yml"),
                 JSON.parse(JSON.generate({ "run" => { "workflow" => "fix", "request" => "do it" } }.merge(script))).to_yaml)
      work = File.join(tmp, "work")
      FileUtils.mkdir_p(work)
      flag = nil
      at = AcceptanceRun.new(dir, work).call do |a|
        flag = flag_for(work, clock: a.clock)
        a.stop_check = flag
        if stop_when
          set = false
          a.clock.on_tick do
            next if set || !File.exist?(a.store.events_path(RUN)) || !stop_when.call(a.events)

            set = true
            flag_for(work, clock: a.clock, boot_id: flag_boot).write!(why: why, id: "s-0001")
          end
        end
      end
      yield at, flag
    end
  end

  def types(events) = events.map { |e| e["type"] }
  def entered(events) = events.select { |e| e["type"] == "step.entered" }.map { |e| e["payload"]["to"] }
  def project(events) = Wf::Signatures.project(events)
  def started?(role) = ->(events) { events.any? { |e| e["type"] == "turn.started" && e["payload"]["role"] == role } }

  SCRIPT_WF = <<~RUBY
    agent :dev, launch: "claude"
    script :tests, run: "bin/test"

    workflow :fix do
      step :verify, by: :tests
      step :build, by: :dev, prompt: "Implement the request."
    end
  RUBY

  # The script requests the stop itself, so the request is set while it runs.
  STOPPING_TEST = <<~SH
    #!/bin/sh
    mkdir -p "$WF_STATE_DIR/../state/wf/daemon"
    mv "$WF_STATE_DIR/../staged/stop.json" "$WF_STATE_DIR/../state/wf/daemon/stop.json"
    echo ok
  SH

  def stage(at) = Wf::Daemon::StopFlag.new({}, dir: File.join(at.tmp, "staged"), boot_id: "boot-a", clock: at.clock)
                                      .write!(why: "kernel update", id: "s-0001")

  def script_run(workflow: SCRIPT_WF, files: {}, &)
    with_tmp do |tmp|
      dir = File.join(tmp, "at")
      FileUtils.mkdir_p(File.join(dir, "bin"))
      File.write(File.join(dir, "workflow.rb"), workflow)
      { "bin/test" => STOPPING_TEST, **files }.each do |path, text|
        File.write(File.join(dir, path), text)
        File.chmod(0o755, File.join(dir, path))
      end
      File.write(File.join(dir, "script.yml"),
                 { "run" => { "workflow" => "fix", "request" => "do it" },
                   "roles" => roles(dev: [turn_with(done("built"))]) }.to_yaml)
      work = File.join(tmp, "work")
      FileUtils.mkdir_p(work)
      flag = nil
      at = AcceptanceRun.new(dir, work).call do |a|
        stage(a)
        a.stop_check = flag = flag_for(work, clock: a.clock)
      end
      yield at, flag
    end
  end

  def test_a_request_set_while_a_script_runs_pauses_after_its_report
    script_run do |at, _flag|
      events = at.events
      assert_equal 75, at.rc
      assert_equal %w[script.started script.ended step.reported run.paused], types(events).last(4)
      paused = events.last
      assert_equal({ "by" => "owner", "why" => "kernel update", "stop" => "s-0001", "waiting" => nil }, paused["payload"])
      assert_equal %w[verify], entered(events)
      refute_includes types(events), "run.ended"
      refute at.store.live?(RUN)
      assert_equal :paused, project(events).state
      assert_includes at.log.string, "wf: run #{RUN} paused (kernel update); wf daemon resume #{RUN}\n"
    end
  end

  def test_a_paused_run_resumed_goes_on_from_the_next_step_to_done
    script_run do |at, flag|
      paused_seq = at.events.last["seq"]
      flag.clear!
      assert_equal 0, at.resume_again
      events = at.events
      i = events.index { |e| e["type"] == "run.resumed" }
      assert_equal({ "by" => "owner", "paused_seq" => paused_seq }, events[i]["payload"])
      assert_equal "run.started", events[i + 1]["type"]
      assert_equal "resume", events[i + 1]["payload"]["cause"]
      assert_equal "step.entered", events[i + 2]["type"]
      assert_equal({ "from" => "verify", "to" => "build" }, events[i + 2]["payload"].slice("from", "to"))
      assert_equal %w[verify build done], entered(events)
      assert_equal 1, types(events).count("script.started")
      assert_equal "done", events.last["payload"]["cause"]
      assert_includes at.log.string, "wf: run #{RUN} resumed after its pause (kernel update)\n"
    end
  end

  # A pause is not the run's end (mvp-closeout's cleanup runs once a run is
  # over): the paused run runs no cleanup, and runs it once when the resumed
  # run ends.
  def test_a_paused_run_runs_its_cleanup_only_when_the_resumed_run_ends
    workflow = SCRIPT_WF.sub("script :tests", "script :teardown, run: \"bin/teardown\"\ncleanup :teardown\nscript :tests")
    script_run(workflow: workflow, files: { "bin/teardown" => "#!/bin/sh\necho torn >> \"$WF_STATE_DIR/../torn\"\n" }) do |at, flag|
      assert_equal 75, at.rc
      assert_empty types(at.events).grep(/cleanup/)
      refute File.exist?(File.join(at.tmp, "torn"))

      flag.clear!
      assert_equal 0, at.resume_again
      events = at.events
      assert_equal %w[cleanup.started cleanup.ended run.ended], types(events).last(3)
      assert_operator types(events).index("cleanup.started"), :>, types(events).index("run.resumed")
      assert_equal "done", events.last["payload"]["cause"]
      assert_equal 1, types(events).count("cleanup.ended")
      assert_equal "torn\n", File.read(File.join(at.tmp, "torn"))
    end
  end

  TWO_AGENTS = <<~RUBY
    agent :dev, launch: "claude"
    agent :reviewer, launch: "claude"

    workflow :fix do
      step :build, by: :dev, prompt: "Implement the request."
      step :review, by: :reviewer, prompt: "Review it."
    end
  RUBY

  def test_a_request_set_during_an_agent_turn_lets_the_turn_end_with_its_result
    script = { "roles" => roles(dev: [turn_with({ "wait" => 2 }, done("built"))], reviewer: [turn_with(done("fine"))]) }
    run_with_stop(TWO_AGENTS, script, stop_when: started?("dev")) do |at, _|
      events = at.events
      assert_equal 75, at.rc
      assert_equal %w[turn.ended run.paused], types(events).last(2)
      assert_equal "reported", events[-2]["payload"]["outcome"]
      assert_equal "build", events.select { |e| e["type"] == "step.reported" }.last["payload"]["step"]
      assert_equal %w[build], entered(events)
    end
  end

  def test_a_request_set_in_the_last_step_still_ends_the_run_done
    script = { "roles" => roles(dev: [turn_with({ "wait" => 2 }, done("built"))]) }
    run_with_stop(WfTestHelpers::HELLO, script, stop_when: started?("dev")) do |at, _|
      assert_equal 0, at.rc
      refute_includes types(at.events), "run.paused"
      assert_equal "done", at.events.last["payload"]["cause"]
    end
  end

  OWNER_WF = <<~RUBY
    agent :dev, launch: "claude"
    human :owner

    workflow :fix do
      step :build, by: :dev, prompt: "Implement the request."
      step :approve, by: :owner, prompt: "Ship it?", exits: [:approve, :changes]
    end
  RUBY

  def test_an_owner_step_pauses_in_place_and_waits_again_after_the_resume
    owner = { "on_turn" => [[{ "wait" => 3 }, { "post" => { "as" => "owner", "exit" => "approve", "text" => "Ship it." } }]] }
    script = { "roles" => roles(dev: [turn_with(done("built"))]), "owner" => owner }
    run_with_stop(OWNER_WF, script, stop_when: started?("owner")) do |at, flag|
      assert_equal 75, at.rc
      paused = at.events.last
      assert_equal "run.paused", paused["type"]
      assert_equal "owner", paused["payload"]["waiting"]
      assert project(at.events).paused
      assert_empty at.owner.results

      flag.clear!
      assert_equal 0, at.resume_again
      events = at.events
      assert_equal 1, events.count { |e| e["type"] == "turn.started" && e["payload"]["role"] == "owner" }
      assert_equal [0], at.owner.results
      assert_equal "approve", events.select { |e| e["type"] == "step.reported" }.last["payload"]["exit"]
      assert_equal "done", events.last["payload"]["cause"]
    end
  end

  ASK_WF = <<~RUBY
    agent :dev, launch: "claude"
    human :owner

    workflow :fix do
      step :build, by: :dev, prompt: "Implement the request."
    end
  RUBY

  def test_an_open_question_pauses_in_place_and_its_answer_is_delivered_after_the_resume
    ask = turn_with({ "ask" => { "text" => "Tabs or spaces?" } })
    owner = { "on_question" => [[{ "wait" => 3 }, { "reply" => { "text" => "Spaces." } }]] }
    script = { "roles" => roles(dev: [ask, turn_with(done("Used spaces."))]), "owner" => owner }
    asked = ->(events) { events.any? { |e| e["type"] == "question.asked" } }
    run_with_stop(ASK_WF, script, stop_when: asked) do |at, flag|
      assert_equal 75, at.rc
      assert_equal "question", at.events.last["payload"]["waiting"]
      refute_includes types(at.events), "question.delivered"

      flag.clear!
      assert_equal 0, at.resume_again
      events = at.events
      assert_equal 1, types(events).count("question.delivered")
      assert_equal 1, types(events).count("turn.started")
      assert_equal "done", events.last["payload"]["cause"]
    end
  end

  # The prompt lets an agent keep working around a `wf ask`: while it is
  # busy the run does not pause, or its later `wf done` would be refused.
  def test_a_busy_agent_with_an_open_question_is_not_paused_under_it
    ask = turn_with({ "ask" => { "text" => "Tabs or spaces?" } }, { "wait" => 3 }, done("Chose tabs myself."))
    script = { "roles" => roles(dev: [ask]), "owner" => { "on_question" => [[{ "wait" => 50 }]] } }
    asked = ->(events) { events.any? { |e| e["type"] == "question.asked" } }
    run_with_stop(ASK_WF, script, stop_when: asked) do |at, flag|
      assert_equal 0, at.rc
      refute_includes types(at.events), "run.paused"
      reported = at.events.find { |e| e["type"] == "step.reported" }
      assert_equal "done", reported["payload"]["exit"]
      flag.clear!
    end
  end

  def test_a_busy_agent_with_an_open_question_is_paused_once_it_goes_idle
    ask = turn_with({ "ask" => { "text" => "Tabs or spaces?" } }, { "wait" => 3 })
    script = { "roles" => roles(dev: [ask]), "owner" => { "on_question" => [[{ "wait" => 50 }]] } }
    asked = ->(events) { events.any? { |e| e["type"] == "question.asked" } }
    run_with_stop(ASK_WF, script, stop_when: asked) do |at, flag|
      assert_equal 75, at.rc
      assert_equal "question", at.events.last["payload"]["waiting"]
      flag.clear!
    end
  end

  def test_nothing_new_starts_while_a_stop_is_requested
    with_tmp do |tmp|
      definition, = trusted_definition(tmp)
      store = Wf::Store.new(File.join(tmp, ".wf"), clock: Wf::FakeClock.new)
      flag = flag_for(tmp)
      flag.write!(why: "kernel update")
      runner = Wf::Runner.new(store: store, definition: definition, workflow: definition.workflow(:fix),
                              adapter: Wf::Adapters::Fake.new({}, clock: Wf::FakeClock.new, post: ->(*) { 0 }), clock: Wf::FakeClock.new,
                              invocation_dir: tmp, wf_bin_dir: Wf::CLI::BIN_DIR, log: StringIO.new, stop_check: flag)
      e = assert_raises(Wf::Runner::Error) { runner.start("do it", run: RUN) }
      assert_equal "wf: wf is stopping (kernel update); nothing new starts until wf daemon start", e.message
      refute File.exist?(store.events_path(RUN))
      refute Dir.exist?(File.join(store.root, "runs", RUN))
    end
  end

  def test_a_resume_is_refused_while_a_stop_is_requested
    script_run do |at, flag|
      assert_equal 75, at.rc
      count = at.events.size
      e = assert_raises(Wf::Runner::Error) { at.resume_again }
      assert_equal "wf: wf is stopping (kernel update); nothing new starts until wf daemon start", e.message
      assert_equal count, at.events.size
      flag.clear!
    end
  end

  def test_another_boots_request_is_ignored
    script = { "roles" => roles(dev: [turn_with({ "wait" => 2 }, done("built"))], reviewer: [turn_with(done("fine"))]) }
    run_with_stop(TWO_AGENTS, script, stop_when: started?("dev"), flag_boot: "boot-b") do |at, _|
      assert_equal 0, at.rc
      refute_includes types(at.events), "run.paused"
    end
  end

  def test_a_stale_run_resumes_without_run_resumed
    run_with_stop(TWO_AGENTS, { "stop_after" => { "type" => "step.reported", "step" => "build" },
                                "roles" => roles(dev: [turn_with(done("built"))], reviewer: [turn_with(done("fine"))]) }) do |at, _|
      assert_equal 0, at.rc
      refute_includes types(at.events), "run.resumed"
    end
  end
end
