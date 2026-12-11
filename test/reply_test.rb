# frozen_string_literal: true

require "test_helper"

# Wf::Actions::Reply and `wf reply --run <id> <text>`: the owner's answer to
# an agent's open question (cycle ask-the-owner 01, decision A1).
class ReplyTest < Minitest::Test
  include WfTestHelpers

  def setup
    @tmp = File.realpath(Dir.mktmpdir("wf-reply"))
    @env = { "WF_STATE_DIR" => File.join(@tmp, ".wf"), "XDG_STATE_HOME" => File.join(@tmp, "state") }
    @key = Wf::OwnerKey.init!(Wf::OwnerKey.dir(@env))
    @store = Wf::Store.new(@env["WF_STATE_DIR"], clock: Wf::FakeClock.new)
  end

  def teardown = FileUtils.rm_rf(@tmp)

  def append(type, payload, author: "runner") = @store.append("r-1", type: type, author: author, payload: payload)

  def asked(key: @key)
    append("workflow.bound", { "workflow" => "fix", "digest" => "d" })
    append("run.started", { "cause" => "start" })
    append("principal.bound", { "role" => "owner", "key_id" => key.key_id, "public_key" => key.public_key })
    append("step.entered", { "from" => nil, "to" => "build", "trigger" => "start", "turn" => 0 })
    append("turn.started", { "role" => "dev", "turn" => 1 })
    append("question.asked", { "step" => "build", "turn" => 1, "text_ref" => @store.put_blob("Tabs or spaces?") },
           author: "agent:r-1/dev")
  end

  def act(text: "Spaces.", key: @key, run: "r-1", live: true)
    call = -> { Wf::Actions::Reply.call(store: @store, run: run, text: text, key: key) }
    live ? @store.hold_run("r-1") { call.call } : call.call
  end

  def cli(*argv, env: @env, live: true)
    out = StringIO.new
    err = StringIO.new
    code = nil
    run = -> { code = Wf::CLI.new(env: env, cwd: @tmp, out: out, err: err, clock: Wf::FakeClock.new).call(["reply", *argv]) }
    live ? @store.hold_run("r-1") { run.call } : run.call
    [code, out.string, err.string]
  end

  def state = Wf::Signatures.project(@store.events("r-1"))

  def assert_rejected(result, code, message)
    assert_instance_of Wf::Actions::Reply::Rejected, result
    assert_equal code, result.code
    assert_includes result.message, message
    assert_includes result.message, "wf: nothing was recorded."
  end

  def test_records_a_signed_answer
    asked
    result = act
    assert_instance_of Wf::Actions::Reply::Ok, result
    e = @store.events("r-1").last
    assert_equal ["question.answered", "owner", @key.key_id], [e["type"], e["author"], e["key_id"]]
    assert_equal({ "question" => "r-1:6", "text_ref" => Digest::SHA256.hexdigest("Spaces.") }, e["payload"])
    assert_includes Wf::Signatures.verified(@store.events("r-1")), e["seq"]
    assert_equal e["payload"]["text_ref"], state.question[:answer_ref]
    assert_empty state.anomalies
  end

  def test_the_cli_records_the_same_answer
    asked
    code, out, = cli("--run", "r-1", "Spaces,", "please.")
    assert_equal 0, code
    assert_equal "r-1:7\n", out
    assert_equal "Spaces, please.", @store.blob(state.question[:answer_ref])
  end

  def test_cli_with_run_but_no_id_is_usage
    asked
    code, _, err = cli("--run")
    assert_equal 64, code
    assert_includes err, "usage: wf reply [--run <id>] [--pick <n|label>] <text>"
  end

  def test_cli_refuses_an_agent
    asked
    code, _, err = cli("--run", "r-1", "x", env: @env.merge("WF_ROLE" => "dev"))
    assert_equal 64, code
    assert_match(/for the owner, not an agent/, err)
  end

  def test_no_open_question
    asked
    act
    assert_rejected act(text: "again"), 67, "wf: the question in run r-1 was already answered at #7."

    FileUtils.rm_rf(@store.root)
    append("workflow.bound", { "workflow" => "fix", "digest" => "d" })
    append("run.started", { "cause" => "start" })
    append("principal.bound", { "role" => "owner", "key_id" => @key.key_id, "public_key" => @key.public_key })
    assert_rejected act, 67, "wf: run r-1 has no open question."
  end

  def test_a_question_closed_with_its_step
    asked
    append("step.entered", { "from" => "build", "to" => "review", "trigger" => "done" })
    assert_rejected act, 67, "wf: run r-1 has no open question (it was asked in step build, which has ended)."
  end

  def test_the_wrong_key
    other = Wf::OwnerKey.init!(File.join(@tmp, "other"))
    asked
    assert_rejected act(key: other), 65, "is not the key bound to run r-1"
    assert_rejected act(key: nil), 64, "wf owner init"
  end

  def test_a_dead_run
    asked
    assert_rejected act(live: false), 67, "not live"
  end

  def test_empty_or_too_long_text
    asked
    assert_rejected act(text: " \n"), 66, "wf: the answer is empty."
    assert_rejected act(text: "x" * (Wf::Store::BLOB_CAP + 1)), 66, "the limit is"
    assert_equal 6, @store.events("r-1").size
  end

  def test_no_such_run
    assert_rejected act(run: "r-9"), 67, "wf: no run r-9"
  end
end
