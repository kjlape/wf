# frozen_string_literal: true

require "test_helper"

# `wf ask`: the agent's question to the owner, one exit code per refusal.
class AskTest < Minitest::Test
  include WfTestHelpers

  def setup
    @tmp = File.realpath(Dir.mktmpdir("wf-ask"))
    @store = Wf::Store.new(File.join(@tmp, ".wf"), clock: Wf::FakeClock.new)
    @env = { "WF_STATE_DIR" => @store.root, "WF_RUN" => "r-1", "WF_ROLE" => "dev" }
  end

  def teardown = FileUtils.rm_rf(@tmp)

  def append(type, payload, author: "runner") = @store.append("r-1", type: type, author: author, payload: payload)

  def open_turn(owner: true)
    append("workflow.bound", { "workflow" => "fix", "digest" => "d" })
    append("run.started", { "cause" => "start" })
    append("principal.bound", { "role" => "owner", "key_id" => "k", "public_key" => "p" }) if owner
    append("step.entered", { "from" => nil, "to" => "build", "trigger" => "start", "turn" => 0 })
    append("turn.started", { "role" => "dev", "turn" => 1 })
  end

  def ask(*words, env: @env, stdin: nil, live: true)
    out = StringIO.new
    err = StringIO.new
    code = nil
    run = -> { code = Wf::CLI.new(env: env, cwd: @tmp, stdin: stdin, out: out, err: err).call(["ask", *words]) }
    live ? @store.hold_run("r-1") { run.call } : run.call
    [code, out.string, err.string]
  end

  def count = @store.events("r-1").size

  def test_0_records_the_question_and_prints_its_id
    open_turn
    code, out, = ask("Use", "tabs", "or", "spaces?")
    assert_equal 0, code
    assert_equal "r-1:6\n", out
    e = @store.events("r-1").last
    assert_equal ["question.asked", "agent:r-1/dev"], [e["type"], e["author"]]
    assert_equal({ "step" => "build", "turn" => 1, "text_ref" => Digest::SHA256.hexdigest("Use tabs or spaces?") },
                 e["payload"])
    assert_equal 6, Wf::Signatures.project(@store.events("r-1")).question[:seq]
  end

  def test_text_from_stdin
    open_turn
    assert_equal 0, ask(stdin: StringIO.new("Which db?\n")).first
    assert_equal "Which db?\n", @store.blob(@store.events("r-1").last["payload"]["text_ref"])
  end

  def test_64_env_contract_missing
    code, _, err = ask("x", env: @env.except("WF_RUN"))
    assert_equal 64, code
    assert_match(/WF_RUN/, err)
    assert_match(/nothing was recorded/, err)
  end

  def test_64_from_a_script_step_says_to_escalate
    open_turn
    code, _, err = ask("x", env: @env.except("WF_ROLE"))
    assert_equal 64, code
    assert_match(/wf ask is for an agent/, err)
    assert_match(/exit 2/, err)
    assert_equal 5, count
  end

  def test_65_no_owner_to_ask
    open_turn(owner: false)
    code, _, err = ask("x")
    assert_equal 65, code
    assert_match(/wf: this run has no owner to ask; if you cannot go on, run wf blocked "<why>"/, err)
    assert_equal 4, count
  end

  def test_66_empty_or_too_long
    open_turn
    assert_equal 66, ask("  ").first
    code, _, err = ask("x" * (Wf::Store::BLOB_CAP + 1))
    assert_equal 66, code
    assert_match(/limit/, err)
    assert_equal 5, count
  end

  def test_67_wrong_role_no_turn_or_not_live
    open_turn
    code, _, err = ask("x", env: @env.merge("WF_ROLE" => "reviewer"))
    assert_equal 67, code
    assert_match(/role reviewer does not perform step "build" \(dev does\)/, err)

    code, _, err = ask("x", live: false)
    assert_equal 67, code
    assert_match(/not live/, err)

    append("turn.ended", { "role" => "dev", "turn" => 1, "outcome" => "no_result" })
    code, _, err = ask("x")
    assert_equal 67, code
    assert_match(/no turn is open/, err)
    assert_equal 6, count
  end

  def test_67_already_an_open_question
    open_turn
    assert_equal 0, ask("first?").first
    code, _, err = ask("second?")
    assert_equal 67, code
    assert_match(/wf: this run already has an open question \(asked at #6\); wait for the answer/, err)
    assert_equal 6, count
  end
end
