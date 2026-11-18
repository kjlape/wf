# frozen_string_literal: true

require "test_helper"

# One test per exit code of the agent write path.
class WritePathTest < Minitest::Test
  include WfTestHelpers

  def setup
    @tmp = File.realpath(Dir.mktmpdir("wf-wp"))
    @store = Wf::Store.new(File.join(@tmp, ".wf"), clock: Wf::FakeClock.new)
    @env = { "WF_STATE_DIR" => @store.root, "WF_RUN" => "r-1", "WF_ROLE" => "dev" }
  end

  def teardown = FileUtils.rm_rf(@tmp)

  def append(type, payload) = @store.append("r-1", type: type, author: "runner", payload: payload)

  def open_turn
    append("workflow.bound", "workflow" => "fix", "digest" => "d")
    append("run.started", "cause" => "start")
    append("step.entered", "from" => nil, "to" => "build", "trigger" => "start", "turn" => 0)
    append("turn.started", "role" => "dev", "turn" => 1)
  end

  # live: true claims the lock for r-1; a run id claims it for that run.
  def post(*argv, env: @env, stdin: nil, live: true)
    out = StringIO.new
    err = StringIO.new
    code = nil
    run = -> { code = Wf::WritePath.new(env: env).call(argv, stdin: stdin, out: out, err: err) }
    live ? @store.hold_run(live == true ? "r-1" : live) { run.call } : run.call
    [code, out.string, err.string]
  end

  def test_0_appends_and_prints_the_event_id
    open_turn
    code, out, = post("step.reported", "exit=done", "all", "good")
    assert_equal 0, code
    assert_equal "r-1:5\n", out
    e = @store.events("r-1").last
    assert_equal "agent:r-1/dev", e["author"]
    assert_equal({ "step" => "build", "exit" => "done", "text_ref" => Digest::SHA256.hexdigest("all good") }, e["payload"])
  end

  def test_text_from_stdin
    open_turn
    code, = post("step.reported", "exit=done", stdin: StringIO.new("from stdin\n"))
    assert_equal 0, code
    assert_equal "from stdin\n", @store.blob(@store.events("r-1").last["payload"]["text_ref"])
  end

  def test_64_env_contract_missing
    code, _, err = post("step.reported", "exit=done", "x", env: @env.except("WF_ROLE"))
    assert_equal 64, code
    assert_match(/WF_ROLE/, err)
  end

  def test_65_exit_not_declared
    open_turn
    code, _, err = post("step.reported", "exit=maybe", "?")
    assert_equal 65, code
    assert_equal <<~MSG, err
      wf: exit "maybe" is not allowed in step "build". Allowed: done, blocked.
      wf: nothing was recorded. Run one of: wf done "<summary>"  |  wf blocked "<why>"
    MSG
    assert_equal 4, @store.events("r-1").size
  end

  def test_65_checks_the_exits_the_log_offers
    open_turn
    append("turn.ended", "turn" => 1, "outcome" => "reported")
    append("step.entered", "from" => "build", "to" => "judge", "trigger" => "done", "turn" => 1,
                           "exits" => %w[approve changes blocked])
    append("turn.started", "role" => "dev", "turn" => 1)
    code, _, err = post("step.reported", "exit=done", "x")
    assert_equal 65, code
    assert_match(/Allowed: approve, changes, blocked\./, err)
    assert_equal 0, post("step.reported", "exit=approve", "ok").first
  end

  def test_65_type_not_postable
    open_turn
    assert_equal 65, post("step.entered", "exit=done", "x").first
  end

  def test_66_unknown_field
    open_turn
    code, _, err = post("step.reported", "exit=done", "author=runner", "x")
    assert_equal 66, code
    assert_match(/unknown field author/, err)
  end

  def test_66_empty_text_and_missing_exit
    open_turn
    assert_equal 66, post("step.reported", "exit=done").first
    assert_equal 66, post("step.reported", "hello").first
  end

  def test_66_text_over_the_cap
    open_turn
    assert_equal 66, post("step.reported", "exit=done", "x" * (Wf::Store::BLOB_CAP + 1)).first
  end

  def test_67_run_already_ended
    open_turn
    append("turn.ended", "turn" => 1, "outcome" => "reported")
    append("step.entered", "from" => "build", "to" => "done", "trigger" => "done", "turn" => 1)
    append("run.ended", "cause" => "done", "rc" => 0)
    code, _, err = post("step.reported", "exit=done", "late")
    assert_equal 67, code
    assert_equal <<~MSG, err
      wf: the run is not live (it is done).
      wf: nothing was recorded. Do not retry.
    MSG
  end

  # There is no WF_STEP: a post is for whatever step the run is in now.
  def test_a_post_is_for_the_current_step
    open_turn
    append("turn.ended", "turn" => 1, "outcome" => "reported")
    append("step.entered", "from" => "build", "to" => "polish", "trigger" => "done", "turn" => 1)
    append("turn.started", "role" => "dev", "turn" => 1)
    assert_equal 0, post("step.reported", "exit=done", "polished").first
    assert_equal "polish", @store.events("r-1").last.dig("payload", "step")
  end

  def test_67_wrong_role
    open_turn
    assert_equal 67, post("step.reported", "exit=done", "x", env: @env.merge("WF_ROLE" => "reviewer")).first
  end

  def test_67_already_accepted_this_turn
    open_turn
    assert_equal 0, post("step.reported", "exit=done", "x").first
    code, _, err = post("step.reported", "exit=blocked", "y")
    assert_equal 67, code
    assert_match(/already accepted/, err)
  end

  def test_67_no_live_runner
    open_turn
    code, _, err = post("step.reported", "exit=done", "x", live: false)
    assert_equal 67, code
    assert_match(/not live/, err)
  end

  def test_67_no_live_runner_message
    open_turn
    _, _, err = post("step.reported", "exit=done", "x", live: false)
    assert_match(/\Awf: run r-1 is not live \(no runner holds its lock\)\./, err)
  end

  # r-1 crashed without run.ended; r-2's runner holding its own lock says
  # nothing about r-1.
  def test_67_a_crashed_run_is_refused_while_another_run_is_live
    open_turn
    before = File.read(@store.events_path("r-1"))
    code, out, err = post("step.reported", "exit=done", "x", live: "r-2")
    assert_equal 67, code
    assert_equal "", out
    assert_match(/\Awf: run r-1 is not live \(no runner holds its lock\)\./, err)
    assert_equal before, File.read(@store.events_path("r-1"))
  end

  def test_67_unknown_run
    assert_equal 67, post("step.reported", "exit=done", "x").first
  end

  def test_68_store_failure
    open_turn
    FileUtils.touch(@store.run_lock_path("r-1"))
    FileUtils.chmod(0o500, File.join(@store.root, "runs", "r-1"))
    FileUtils.chmod(0o400, @store.events_path("r-1"))
    FileUtils.rm_rf(File.join(@store.root, "blobs", Digest::SHA256.hexdigest("x")))
    code, _, err = post("step.reported", "exit=done", "x")
    assert_equal 68, code
    assert_match(/could not record/, err)
  ensure
    FileUtils.chmod(0o700, File.join(@store.root, "runs", "r-1"))
    FileUtils.chmod(0o600, @store.events_path("r-1"))
  end
end
