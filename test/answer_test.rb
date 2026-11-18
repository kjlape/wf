# frozen_string_literal: true

require "test_helper"

# `wf answer [--run <id>] <exit> [text]`: the owner's write path. Same exit
# codes as the agent's, plus one more check: the key must be the run's.
class AnswerTest < Minitest::Test
  include WfTestHelpers

  def setup
    @tmp = File.realpath(Dir.mktmpdir("wf-answer"))
    @env = { "WF_STATE_DIR" => File.join(@tmp, ".wf"), "XDG_STATE_HOME" => File.join(@tmp, "state") }
    @key = Wf::OwnerKey.init!(Wf::OwnerKey.dir(@env))
    @store = Wf::Store.new(@env["WF_STATE_DIR"], clock: Wf::FakeClock.new)
  end

  def teardown = FileUtils.rm_rf(@tmp)

  def append(type, payload, run: "r-1") = @store.append(run, type: type, author: "runner", payload: payload)

  def owner_turn(run: "r-1", key: @key)
    append("workflow.bound", { "workflow" => "fix", "digest" => "d" }, run: run)
    append("run.started", { "cause" => "start" }, run: run)
    append("principal.bound", { "role" => "owner", "key_id" => key.key_id, "public_key" => key.public_key }, run: run)
    append("step.entered", { "from" => nil, "to" => "approve", "trigger" => "start", "turn" => 0,
                             "exits" => %w[approve changes blocked] }, run: run)
    append("turn.started", { "role" => "owner", "turn" => 1 }, run: run)
  end

  def answer(*argv, env: @env, live: true, stdin: nil)
    out = StringIO.new
    err = StringIO.new
    code = nil
    run = -> { code = Wf::Answer.new(env: env, cwd: @tmp).call(argv, stdin: stdin, out: out, err: err) }
    live ? @store.with_run_lock { @store.claim("r-1"); run.call } : run.call
    [code, out.string, err.string]
  end

  def test_0_appends_a_signed_owner_report
    owner_turn
    code, out, = answer("changes", "Rename", "copyBtn.")
    assert_equal [0, "r-1:6\n"], [code, out]
    e = @store.events("r-1").last
    assert_equal ["owner", { "step" => "approve", "exit" => "changes", "text_ref" => Digest::SHA256.hexdigest("Rename copyBtn.") }],
                 [e["author"], e["payload"]]
    assert_equal Set[6], Wf::Signatures.verified(@store.events("r-1"))
    assert_equal "changes", Wf::Signatures.project(@store.events("r-1")).report["exit"]
  end

  def test_text_is_optional_and_may_come_from_stdin
    owner_turn
    assert_equal 0, answer("approve", stdin: StringIO.new("Ship it.\n")).first
    assert_equal "Ship it.\n", @store.blob(@store.events("r-1").last.dig("payload", "text_ref"))
  end

  def test_run_defaults_to_the_latest_and_can_be_named
    owner_turn
    assert_equal 0, answer("--run", "r-1", "approve", "ok").first
    code, _, err = answer("--run", "r-9", "approve")
    assert_equal 67, code
    assert_match(/no run r-9/, err)
  end

  def test_64_without_an_owner_key
    owner_turn
    code, _, err = answer("approve", env: @env.merge("XDG_STATE_HOME" => File.join(@tmp, "nobody")))
    assert_equal 64, code
    assert_match(/no owner key.*wf owner init/, err)
  end

  def test_64_from_inside_an_agent
    owner_turn
    code, _, err = answer("approve", env: @env.merge("WF_ROLE" => "dev"))
    assert_equal 64, code
    assert_match(/for the owner, not an agent/, err)
    assert_equal 5, @store.events("r-1").size
  end

  def test_64_usage
    assert_equal 64, answer.first
    assert_equal 64, answer("--run").first
  end

  def test_65_exit_not_offered
    owner_turn
    code, _, err = answer("done", "x")
    assert_equal 65, code
    assert_match(/exit "done" is not allowed in step "approve". Allowed: approve, changes, blocked/, err)
  end

  def test_65_a_key_other_than_the_bound_one
    other = Wf::OwnerKey.init!(File.join(@tmp, "other"))
    owner_turn(key: other)
    code, _, err = answer("approve")
    assert_equal 65, code
    assert_match(/not the key bound to run r-1/, err)
    assert_equal 5, @store.events("r-1").size
  end

  def test_67_no_human_step_open
    owner_turn
    append("turn.ended", { "role" => "owner", "turn" => 1, "outcome" => "reported" })
    code, _, err = answer("approve")
    assert_equal 67, code
    assert_match(/no owner step is waiting for an answer in run r-1/, err)
  end

  def test_67_already_answered
    owner_turn
    assert_equal 0, answer("approve").first
    assert_equal 67, answer("changes").first
  end

  def test_67_no_live_runner
    owner_turn
    code, _, err = answer("approve", live: false)
    assert_equal 67, code
    assert_match(/not live/, err)
  end

  def test_an_agent_cannot_post_as_the_owner
    owner_turn
    agent_env = { "WF_STATE_DIR" => @env["WF_STATE_DIR"], "WF_RUN" => "r-1", "WF_ROLE" => "owner" }
    code = nil
    @store.with_run_lock { @store.claim("r-1"); code = Wf::WritePath.new(env: agent_env).call(%w[step.reported exit=approve author=owner x], out: StringIO.new, err: StringIO.new) }
    assert_equal 66, code
    err = StringIO.new
    @store.with_run_lock { @store.claim("r-1"); code = Wf::WritePath.new(env: agent_env).call(%w[step.reported exit=approve x], out: StringIO.new, err: err) }
    assert_equal 67, code, "an agent whose role shares the owner's name cannot answer for them"
    assert_match(/waiting for the owner; only they can answer it/, err.string)
    assert_equal 5, @store.events("r-1").size

    @store.append("r-1", type: "step.reported", author: "agent:r-1/owner",
                         payload: { "step" => "approve", "exit" => "approve", "text_ref" => "abc" })
    s = Wf::Signatures.project(@store.events("r-1"))
    assert_nil s.report, "appended directly, it is still inert"
    assert_match(/waiting for the owner/, s.anomalies.last[:reason])
  end
end
