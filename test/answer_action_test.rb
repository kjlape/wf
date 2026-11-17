# frozen_string_literal: true

require "test_helper"

# Wf::Actions::Answer: everything `wf answer` does after parsing its
# arguments, shared with the TUI so the two cannot drift apart.
class AnswerActionTest < Minitest::Test
  include WfTestHelpers

  def setup
    @tmp = File.realpath(Dir.mktmpdir("wf-answer-action"))
    @key = Wf::OwnerKey.init!(File.join(@tmp, "key"))
  end

  def teardown = FileUtils.rm_rf(@tmp)

  def env_for(name) = { "WF_STATE_DIR" => File.join(@tmp, name, ".wf"), "XDG_STATE_HOME" => File.join(@tmp, "state") }

  def store_for(name) = Wf::Store.new(env_for(name)["WF_STATE_DIR"], clock: Wf::FakeClock.new)

  def owner_turn(store, run: "r-1", key: @key)
    a = ->(type, payload) { store.append(run, type: type, author: "runner", payload: payload) }
    a.call("workflow.bound", { "workflow" => "fix", "digest" => "d" })
    a.call("run.started", { "cause" => "start" })
    a.call("principal.bound", { "role" => "owner", "key_id" => key.key_id, "public_key" => key.public_key })
    a.call("step.entered", { "from" => nil, "to" => "approve", "trigger" => "start", "turn" => 0,
                             "exits" => %w[approve changes blocked] })
    a.call("turn.started", { "role" => "owner", "turn" => 1 })
  end

  def act(store, run: nil, exit: "approve", text: "ok", key: @key, live: true)
    call = -> { Wf::Actions::Answer.call(store: store, run: run, exit: exit, text: text, key: key) }
    live ? store.with_run_lock(&call) : call.call
  end

  def cli(name, *argv, live: true)
    env = env_for(name)
    FileUtils.mkdir_p(File.join(@tmp, "state"))
    FileUtils.rm_rf(Wf::OwnerKey.dir(env))
    FileUtils.cp_r(File.join(@tmp, "key"), Wf::OwnerKey.dir(env))
    err = StringIO.new
    code = nil
    run = -> { code = Wf::Answer.new(env: env, cwd: @tmp).call(argv, out: StringIO.new, err: err) }
    live ? store_for(name).with_run_lock(&run) : run.call
    [code, err.string]
  end

  def test_ok_returns_the_appended_event
    store = store_for("a")
    owner_turn(store)
    result = act(store, exit: "changes", text: "Rename copyBtn.")
    assert_instance_of Wf::Actions::Answer::Ok, result
    assert_equal store.events("r-1").last, result.event
    assert_equal Set[6], Wf::Signatures.verified(store.events("r-1"))
  end

  def test_the_action_and_the_cli_append_byte_identical_events
    action_store = store_for("a")
    cli_store = store_for("c")
    owner_turn(action_store)
    owner_turn(cli_store)

    assert_instance_of Wf::Actions::Answer::Ok, act(action_store, exit: "changes", text: "Rename copyBtn.")
    assert_equal 0, cli("c", "changes", "Rename", "copyBtn.").first

    lines = [action_store, cli_store].map { |s| File.readlines(s.events_path("r-1")).last }
    assert_equal lines.first, lines.last
    event = JSON.parse(lines.first)
    assert_equal ["owner", @key.key_id], [event["author"], event["key_id"]]
    assert_equal Set[6], Wf::Signatures.verified(cli_store.events("r-1"))
  end

  # Each rejection the action can make, with the CLI's code and text for the
  # same store and inputs.
  def assert_same_rejection(code, pattern, exit: "approve", text: "ok", live: true, key: @key, run: nil)
    stores = %w[a c].to_h { |n| [n, store_for(n)] }
    stores.each_value { |s| yield s }
    result = act(stores["a"], run: run, exit: exit, text: text, key: key, live: live)
    assert_instance_of Wf::Actions::Answer::Rejected, result
    assert_equal code, result.code
    assert_match pattern, result.message
    before = stores["c"].runs.sum { |r| stores["c"].events(r).size }
    argv = [*(run ? ["--run", run] : []), exit, text]
    assert_equal [code, "#{result.message}\n"], cli("c", *argv, live: live)
    assert_equal before, stores["c"].runs.sum { |r| stores["c"].events(r).size }, "nothing was recorded"
  end

  def test_64_without_a_key
    store = store_for("a")
    owner_turn(store)
    result = act(store, key: nil)
    assert_equal [64, true], [result.code, result.message.include?("wf owner init")]
  end

  def test_64_without_an_exit
    store = store_for("a")
    owner_turn(store)
    assert_equal 64, act(store, exit: "").code
    assert_equal 64, act(store, exit: nil).code
  end

  def test_65_exit_not_offered
    assert_same_rejection(65, /exit "done" is not allowed/, exit: "done") { |s| owner_turn(s) }
  end

  def test_65_a_key_other_than_the_bound_one
    other = Wf::OwnerKey.init!(File.join(@tmp, "other"))
    assert_same_rejection(65, /not the key bound to run r-1/) { |s| owner_turn(s, key: other) }
  end

  def test_66_text_over_the_blob_cap
    assert_same_rejection(66, /the limit is/, text: "x" * (Wf::Store::BLOB_CAP + 1)) { |s| owner_turn(s) }
  end

  def test_67_no_runs
    assert_same_rejection(67, /no runs in/) { |_| }
  end

  def test_67_no_such_run
    assert_same_rejection(67, /no run r-9/, run: "r-9") { |s| owner_turn(s) }
  end

  def test_67_no_owner_step_open
    assert_same_rejection(67, /no owner step is waiting/) do |s|
      owner_turn(s)
      s.append("r-1", type: "turn.ended", author: "runner", payload: { "role" => "owner", "turn" => 1, "outcome" => "reported" })
    end
  end

  def test_67_not_live
    assert_same_rejection(67, /not live/, live: false) { |s| owner_turn(s) }
  end

  def test_68_unreadable_run
    assert_same_rejection(68, /cannot read run r-1/, run: "r-1") do |s|
      owner_turn(s)
      File.write(s.events_path("r-1"), "not json\n", mode: "a")
    end
  end
end
