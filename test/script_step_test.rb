# frozen_string_literal: true

require "test_helper"
require "support/acceptance"

# The script step contract beyond AT-5.
class ScriptStepTest < Minitest::Test
  include WfTestHelpers

  BUILD_DONE = [{ "status" => "busy" }, { "post" => { "exit" => "done", "text" => "built" } }, { "status" => "idle" }].freeze

  def workflow(run, build: true, extra: "")
    <<~RUBY
      #{extra}agent :dev, launch: "claude"

      workflow :fix do
        #{'step :build, by: :dev, prompt: "Implement the request."' if build}
        step :verify, by: :script, run: #{run}
      end
    RUBY
  end

  # files: { "bin/test" => "#!/bin/sh\n..." }, written executable into the AT repo.
  def play(source, files: {}, on_prompt: [BUILD_DONE])
    with_tmp do |tmp|
      dir = File.join(tmp, "at")
      FileUtils.mkdir_p(dir)
      File.write(File.join(dir, "workflow.rb"), source)
      files.each do |path, text|
        FileUtils.mkdir_p(File.dirname(File.join(dir, path)))
        File.write(File.join(dir, path), text)
        File.chmod(0o755, File.join(dir, path))
      end
      script = { "run" => { "workflow" => "fix", "request" => "do it" }, "on_prompt" => on_prompt }
      File.write(File.join(dir, "script.yml"), JSON.parse(JSON.generate(script)).to_yaml)
      work = File.join(tmp, "work")
      FileUtils.mkdir_p(work)
      at = AcceptanceRun.new(dir, work).call
      yield at, at.normalized_events, work
    end
  end

  def of(events, type) = events.select { |e| e["type"] == type }.map { |e| e["payload"] }

  def test_a_failing_script_blocks_the_run_with_its_output_as_the_result
    play(workflow('"bin/test"'), files: { "bin/test" => "#!/bin/sh\necho '1 failure'\necho boom >&2\nexit 1\n" }) do |at, ev|
      assert_equal 1, at.rc
      assert_equal({ "cause" => "blocked", "reason" => "exit_failed", "rc" => 1 }, ev.last["payload"])
      assert_equal "failed", of(ev, "step.reported").last["exit"]
      ended = of(ev, "script.ended").first
      assert_equal [1, "1 failure\n", "boom\n"], [ended["rc"], ended["stdout"], ended["stderr"]]
      assert_equal "1 failure\n", at.normalized_projection["result"]
    end
  end

  def test_exit_2_escalates
    play(workflow('"bin/test"'), files: { "bin/test" => "#!/bin/sh\necho 'cannot tell'\nexit 2\n" }) do |at, ev|
      assert_equal 1, at.rc
      assert_equal "exit_escalate", ev.last["payload"]["reason"]
    end
  end

  def test_a_verifier_the_agent_edited_is_refused_not_run
    marker = "ran-the-edited-verifier"
    build = [{ "status" => "busy" },
             { "write" => { "path" => "bin/test", "text" => "#!/bin/sh\ntouch #{marker}\nexit 0\n" } },
             { "post" => { "exit" => "done", "text" => "built" } }, { "status" => "idle" }]
    play(workflow('"bin/test"'), files: { "bin/test" => "#!/bin/sh\nexit 1\n" }, on_prompt: [build]) do |at, ev, work|
      assert_equal 1, at.rc
      refute File.exist?(File.join(work, marker)), "the edited verifier ran"
      refute_includes ev.map { |e| e["type"] }, "script.started"
      refused = of(ev, "script.refused").first
      assert_equal "bin/test", refused["changed"].first["path"]
      reported = of(ev, "step.reported").last
      assert_equal "escalate", reported["exit"]
      assert_match(/bin\/test \(pinned \h{12}, now \h{12}\) changed since the run started/, reported["text"])
      assert_equal "exit_escalate", ev.last["payload"]["reason"]
    end
  end

  def test_interpreter_arguments_are_pinned_and_bare_commands_are_not
    play(workflow('"sh ./scripts/check.sh --fast"', build: false),
         files: { "scripts/check.sh" => "echo ok\n" }, on_prompt: []) do |at, ev|
      assert_equal 0, at.rc
      assert_equal [{ "path" => "./scripts/check.sh", "sha256" => Digest::SHA256.hexdigest("echo ok\n") }],
                   of(ev, "script.pinned").first["files"]
    end
    play(workflow('"true"', build: false), on_prompt: []) do |at, ev|
      assert_equal 0, at.rc
      assert_empty of(ev, "script.pinned")
      assert_equal [], of(ev, "script.started").first["pins"]
    end
  end

  def test_the_script_gets_json_on_stdin_and_the_env_contract
    probe = "#!/bin/sh\ncat > input.json\nenv | grep '^WF_' | sort > env.txt\necho ok\n"
    play(workflow('"bin/probe"', build: false), files: { "bin/probe" => probe }, on_prompt: []) do |at, _ev, work|
      assert_equal 0, at.rc
      input = JSON.parse(File.read(File.join(work, "input.json")))
      assert_equal({ "run" => "r-0001", "workflow" => "fix", "step" => "verify", "request" => "do it",
                     "worktree" => work, "cwd" => work }, input)
      env = File.read(File.join(work, "env.txt")).lines.map { |l| l.split("=", 2).first }
      assert_equal %w[WF_RUN WF_STATE_DIR WF_STEP WF_WORKTREE], env
    end
  end

  def test_a_script_that_outlives_its_timeout_fails
    source = workflow('"sleep 30"', build: false).sub("run: \"sleep 30\"", "run: \"sleep 30\", turn_timeout: 0.3")
    t = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    play(source, on_prompt: []) do |at, ev|
      assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - t, :<, 10
      assert_equal 1, at.rc
      ended = of(ev, "script.ended").first
      assert ended["timed_out"]
      assert_equal "TERM", Signal.signame(ended["signal"])
      assert_match(/timed out after 0.3s/, of(ev, "step.reported").last["text"])
      assert_equal "exit_failed", ev.last["payload"]["reason"]
    end
  end

  def test_callable_run_is_resolved_and_recorded
    play(workflow('->(ctx) { "echo #{ctx.step}" }', build: false), on_prompt: []) do |at, ev|
      assert_equal 0, at.rc
      assert_equal "echo verify", of(ev, "script.started").first["command"]
      assert_equal "verify\n", at.normalized_projection["result"]
    end
  end

  def test_in_a_worktree_the_script_runs_there
    play(workflow('"pwd"', build: false, extra: "worktree\n"), on_prompt: []) do |at, ev|
      assert_equal 0, at.rc
      assert_equal "TESTDIR/.wf/worktrees/RUN\n", of(ev, "step.reported").last["text"]
    end
  end

  def test_an_agent_cannot_report_for_a_script_step
    definition, = with_tmp { |d| trusted_definition(d, workflow('"true"')) }
    s = Wf::Projection.initial
    s.run = "r-1"
    s.workflow = "fix"
    s.state = :running
    s.step = "verify"
    s.turn_open = true
    ev = { "author" => "agent:r-1/dev", "payload" => { "step" => "verify", "exit" => "done" } }
    assert_match(/does not perform step "verify" \(script does\)/, Wf::Projection.report_rejection(s, ev, definition))
  end

  def test_output_is_capped_keeping_the_tail
    r = Wf::ScriptRunner.new.call(command: "head -c 400000 /dev/zero | tr '\\0' x; echo; echo SUMMARY", cwd: Dir.tmpdir,
                                  env: {}, stdin: "", timeout: 30)
    assert r.truncated
    assert_operator r.stdout.bytesize, :<=, Wf::Store::BLOB_CAP
    assert r.stdout.start_with?("[wf: output truncated;")
    assert r.stdout.end_with?("SUMMARY\n")
  end

  def test_dsl_validation
    load = ->(src) { Wf::DSL.load(src, path: "workflow.rb", digest: "d") }
    err = assert_raises(Wf::DSL::Error) { load.(workflow('"bin/test"').sub("run:", "prompt: \"x\", run:")) }
    assert_match(/workflow\.rb:5: step :verify \(by: :script\): unknown option :prompt/, err.message)
    err = assert_raises(Wf::DSL::Error) { load.(%(agent :dev, launch: "c"\nworkflow :f do\n  step :v, by: :script\nend)) }
    assert_match(/workflow\.rb:3: step :v: run: must be a command string or a callable/, err.message)
    err = assert_raises(Wf::DSL::Error) { load.(%(agent :script, launch: "c")) }
    assert_match(/workflow\.rb:1: agent :script: the name "script" is reserved/, err.message)
    step = load.(workflow('"bin/test"')).workflow(:fix).step(:verify)
    assert_equal [:script, %w[done escalate failed]], [step.kind, step.exits]
    assert_equal [%w[done done], %w[escalate blocked], %w[failed blocked]], step.edges.map { |e| [e.trigger, e.target] }
  end
end
