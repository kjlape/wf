# frozen_string_literal: true

require "test_helper"

# The inbox names another project's run as `<run>@<project>`; every command
# it prints that hint for takes that id and acts on the run's own root.
class RouteProjectsTest < Minitest::Test
  include WfTestHelpers

  # Two directories that are not git repositories, lush (here) and grove (noted),
  # each with its state in <dir>/.wf.
  def setup
    @tmp = File.realpath(Dir.mktmpdir("wf-route"))
    @env = { "XDG_STATE_HOME" => File.join(@tmp, "state"), "HOME" => @tmp, "PATH" => ENV.fetch("PATH") }
    @key = Wf::OwnerKey.init!(Wf::OwnerKey.dir(@env))
    @clock = Wf::FakeClock.new
    @lush = File.join(@tmp, "lush")
    @grove = File.join(@tmp, "grove")
    FileUtils.mkdir_p([@lush, @grove])
    @store = Wf::Store.new(File.join(@grove, ".wf"), clock: @clock)
    @here = Wf::Store.new(File.join(@lush, ".wf"), clock: @clock)
  end

  def teardown = FileUtils.rm_rf(@tmp)

  def note_grove = Wf::Projects.new(@env).note(Wf::Project.resolve(cwd: @grove, env: @env))

  def append(run, type, payload, author: "runner") = @store.append(run, type: type, author: author, payload: payload)

  def turn(run, role: "dev", exits: nil, step: "build")
    append(run, "workflow.bound", { "workflow" => "fix", "digest" => "d" })
    append(run, "run.started", { "cause" => "start" })
    append(run, "principal.bound", { "role" => "owner", "key_id" => @key.key_id, "public_key" => @key.public_key })
    entered = { "from" => nil, "to" => step, "trigger" => "start", "turn" => 0 }
    entered["exits"] = exits if exits
    append(run, "step.entered", entered)
    append(run, "turn.started", { "role" => role, "turn" => 1, "prompt_ref" => @store.put_blob("Ship it?") })
    note_grove
  end

  def wf(*args, cwd: @lush)
    out = StringIO.new
    err = StringIO.new
    code = Wf::CLI.start(args, env: @env, cwd: cwd, out: out, err: err, clock: @clock)
    [code, out.string, err.string]
  end

  def test_wf_answer_routes_a_qualified_run_to_its_root
    turn("r-a", role: "owner", step: "approve", exits: %w[approve changes])
    code, _out, err = @store.hold_run("r-a") { wf("answer", "--run", "r-a@grove", "approve", "fine") }
    assert_equal 0, code, err
    last = @store.events("r-a").last
    assert_equal "step.reported", last["type"]
    assert_equal "approve", last.dig("payload", "exit")
    refute Dir.exist?(File.join(@here.root, "runs"))
  end

  def test_wf_reply_routes_a_qualified_run_to_its_root
    turn("r-a")
    append("r-a", "question.asked", { "step" => "build", "turn" => 1, "text_ref" => @store.put_blob("Which?") },
           author: "agent:r-a/dev")
    code, _out, err = @store.hold_run("r-a") { wf("reply", "--run", "r-a@grove", "the first") }
    assert_equal 0, code, err
    assert_equal "question.answered", @store.events("r-a").last["type"]
  end

  def test_wf_dismiss_routes_a_qualified_run_to_its_root
    turn("r-a")
    append("r-a", "run.ended", { "cause" => "blocked", "reason" => "exit_blocked", "rc" => 1 })
    code, _out, err = wf("dismiss", "r-a@grove", "seen")
    assert_equal 0, code, err
    assert_equal "run.dismissed", @store.events("r-a").last["type"]
  end

  def test_wf_events_show_and_status_read_a_qualified_run
    turn("r-a")
    code, out, err = wf("events", "r-a@grove")
    assert_equal 0, code, err
    assert_equal @store.events("r-a").size, out.lines.size
    code, out, err = wf("status", "r-a@grove")
    assert_equal 0, code, err
    assert_match(/^step:\s+build/, out)
    code, _out, err = wf("show", "r-a@grove")
    assert_equal 0, code, err
  end

  def test_an_unknown_project_is_refused_by_name
    turn("r-a")
    [%w[events r-a@nowhere], %w[show r-a@nowhere], %w[dismiss r-a@nowhere x],
     %w[answer --run r-a@nowhere approve], %w[reply --run r-a@nowhere hi], %w[resume r-a@nowhere]].each do |args|
      code, _out, err = wf(*args)
      refute_equal 0, code, args.join(" ")
      assert_match(/no project nowhere/, err, args.join(" "))
    end
  end

  def test_a_plain_run_is_still_this_projects
    @here.append("r-h", type: "workflow.bound", author: "runner", payload: { "workflow" => "fix", "digest" => "d" })
    @here.append("r-h", type: "run.started", author: "runner", payload: { "cause" => "start" })
    code, out, err = wf("events", "r-h")
    assert_equal 0, code, err
    assert_equal 2, out.lines.size
  end
end
