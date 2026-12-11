# frozen_string_literal: true

require "test_helper"

# Wf::Actions::Reply.call(pick:) and `wf reply --pick <n|label> [note]`: the
# owner answers an agent's question by picking one of its options (cycle
# structured-questions 02). The pick is resolved here, once, for the CLI and
# the TUI.
class ReplyPickTest < Minitest::Test
  include WfTestHelpers

  OPTIONS = [{ "label" => "Spaces", "description" => "matches the repo" },
             { "label" => "Tabs", "description" => "matches .editorconfig" }].freeze

  def setup
    @tmp = File.realpath(Dir.mktmpdir("wf-reply-pick"))
    @env = { "WF_STATE_DIR" => File.join(@tmp, ".wf"), "XDG_STATE_HOME" => File.join(@tmp, "state") }
    @key = Wf::OwnerKey.init!(Wf::OwnerKey.dir(@env))
    @store = Wf::Store.new(@env["WF_STATE_DIR"], clock: Wf::FakeClock.new)
  end

  def teardown = FileUtils.rm_rf(@tmp)

  def append(type, payload, author: "runner") = @store.append("r-1", type: type, author: author, payload: payload)

  def asked(options: OPTIONS)
    append("workflow.bound", { "workflow" => "fix", "digest" => "d" })
    append("run.started", { "cause" => "start" })
    append("principal.bound", { "role" => "owner", "key_id" => @key.key_id, "public_key" => @key.public_key })
    append("step.entered", { "from" => nil, "to" => "build", "trigger" => "start", "turn" => 0 })
    append("turn.started", { "role" => "dev", "turn" => 1 })
    payload = { "step" => "build", "turn" => 1, "text_ref" => @store.put_blob("Tabs or spaces?") }
    payload["options"] = options if options
    append("question.asked", payload, author: "agent:r-1/dev")
  end

  def act(pick:, text: "", live: true)
    call = -> { Wf::Actions::Reply.call(store: @store, run: "r-1", text: text, key: @key, pick: pick) }
    live ? @store.hold_run("r-1") { call.call } : call.call
  end

  def cli(*argv)
    out = StringIO.new
    err = StringIO.new
    code = nil
    @store.hold_run("r-1") do
      code = Wf::CLI.new(env: @env, cwd: @tmp, stdin: StringIO.new(""), out: out, err: err, clock: Wf::FakeClock.new)
                  .call(["reply", *argv])
    end
    [code, out.string, err.string]
  end

  def last = @store.events("r-1").last
  def state = Wf::Signatures.project(@store.events("r-1"))

  def assert_rejected(result, code, *messages)
    assert_instance_of Wf::Actions::Reply::Rejected, result
    assert_equal code, result.code
    messages.each { |m| assert_includes result.message, m }
    assert_includes result.message, "wf: nothing was recorded."
    assert_equal 6, @store.events("r-1").size
  end

  def test_a_number_picks_its_option
    asked
    assert_instance_of Wf::Actions::Reply::Ok, act(pick: 2)
    assert_equal({ "question" => "r-1:6", "text_ref" => Digest::SHA256.hexdigest(""), "pick" => "Tabs" }, last["payload"])
    assert_includes Wf::Signatures.verified(@store.events("r-1")), last["seq"]
    assert_equal "Tabs", state.question[:pick]
    assert_empty state.anomalies
  end

  def test_a_digit_string_is_a_number
    asked
    act(pick: "1")
    assert_equal "Spaces", last["payload"]["pick"]
  end

  def test_a_label_matches_without_case_and_records_the_agents_label
    asked
    act(pick: "tABS", text: "and fix .editorconfig")
    assert_equal "Tabs", last["payload"]["pick"]
    assert_equal "and fix .editorconfig", @store.blob(state.question[:answer_ref])
  end

  def test_no_prefix_matching
    asked
    assert_rejected act(pick: "Tab"), 66, 'wf: no option "Tab"; the options are:',
                    "  1. Spaces — matches the repo", "  2. Tabs — matches .editorconfig"
  end

  def test_a_number_outside_the_options
    asked
    assert_rejected act(pick: 3), 66, "wf: no option 3; the options are:", "  2. Tabs — matches .editorconfig"
    assert_rejected act(pick: "0"), 66, "wf: no option 0;"
  end

  def test_other_is_refused_naming_a_plain_reply
    asked
    assert_rejected act(pick: "Other", text: "x"), 66, "wf: other is not an option to pick",
                    'wf reply --run r-1 "<text>"'
  end

  def test_an_empty_pick_is_refused
    asked
    assert_rejected act(pick: " "), 66, "wf: --pick needs an option's number or label."
  end

  def test_a_pick_on_a_question_without_options
    asked(options: nil)
    assert_rejected act(pick: 1), 67, "wf: the question in run r-1 offers no options to pick",
                    'wf reply --run r-1 "<text>"'
  end

  def test_todays_refusals_come_first
    asked
    act(pick: 1)
    result = act(pick: "nope")
    assert_equal 67, result.code
    assert_includes result.message, "already answered"
  end

  def test_a_dead_run_comes_before_the_pick
    asked
    result = act(pick: "nope", live: false)
    assert_equal 67, result.code
    assert_includes result.message, "not live"
  end

  def test_a_plain_reply_to_a_question_with_options_records_no_pick
    asked
    act(pick: nil, text: "Neither.")
    assert_equal({ "question" => "r-1:6", "text_ref" => Digest::SHA256.hexdigest("Neither.") }, last["payload"])
  end

  def test_a_plain_reply_to_a_question_with_options_is_refused_when_empty
    asked
    assert_rejected act(pick: nil, text: " "), 66, "wf: the answer is empty."
  end

  def test_the_cli_picks_by_number_with_a_note
    asked
    code, out, = cli("--run", "r-1", "--pick", "2", "and", "fix", ".editorconfig")
    assert_equal [0, "r-1:7\n"], [code, out]
    assert_equal "Tabs", state.question[:pick]
    assert_equal "and fix .editorconfig", @store.blob(state.question[:answer_ref])
  end

  def test_the_cli_takes_pick_and_run_in_either_order_or_no_run
    asked
    assert_equal 0, cli("--pick", "Tabs", "--run", "r-1", "note").first
    assert_equal "Tabs", last["payload"]["pick"]
    assert_equal "note", @store.blob(state.question[:answer_ref])
  end

  def test_the_cli_picks_without_run_or_note
    asked
    assert_equal 0, cli("--pick", "spaces").first
    assert_equal "Spaces", last["payload"]["pick"]
    assert_equal "", @store.blob(state.question[:answer_ref])
  end

  def test_the_cli_refuses_pick_without_a_value
    asked
    code, _, err = cli("--run", "r-1", "--pick")
    assert_equal 66, code
    assert_equal "wf: --pick needs an option's number or label.\nwf: nothing was recorded.\n", err
    assert_equal 6, @store.events("r-1").size
  end

  def test_the_cli_refuses_other_and_an_unknown_pick
    asked
    code, _, err = cli("--pick", "other", "x")
    assert_equal 66, code
    assert_includes err, 'run wf reply --run r-1 "<text>".'
    code, _, err = cli("--pick", "5")
    assert_equal 66, code
    assert_includes err, "wf: no option 5; the options are:\n  1. Spaces — matches the repo\n"
    assert_equal 6, @store.events("r-1").size
  end

  def test_usage_names_the_pick_flag
    assert_includes Wf::CLI::USAGE, "wf reply [--run <id>] [--pick <n|label>] [text]"
  end
end
