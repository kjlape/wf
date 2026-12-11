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

  def test_options_are_recorded_inline_with_and_without_descriptions
    open_turn
    code, out, = ask("--option", " Spaces : matches the rest of the repo ", "--option", "Tabs", "Tabs", "or", "spaces?")
    assert_equal [0, "r-1:6\n"], [code, out]
    p = @store.events("r-1").last["payload"]
    assert_equal [{ "label" => "Spaces", "description" => "matches the rest of the repo" },
                  { "label" => "Tabs", "description" => nil }], p["options"]
    assert_equal "Tabs or spaces?", @store.blob(p["text_ref"])
  end

  def test_only_the_first_colon_space_splits_label_from_description
    open_turn
    assert_equal 0, ask("--option", "A: b: c", "--option", "D:E", "q?").first
    assert_equal [{ "label" => "A", "description" => "b: c" }, { "label" => "D:E", "description" => nil }],
                 @store.events("r-1").last["payload"]["options"]
  end

  def test_a_plain_ask_records_no_options_key
    open_turn
    assert_equal 0, ask("q?").first
    refute @store.events("r-1").last["payload"].key?("options")
  end

  def test_66_a_bad_set_of_options_records_nothing
    open_turn
    long = "x" * 41
    {
      %w[--option A] => /one option; offer 2 to 4, or none/,
      %w[--option A --option B --option C --option D --option E] => /5 options; offer at most 4/,
      ["--option", ": why", "--option", "B"] => /option 1 has an empty label/,
      %w[--option Tabs --option tabs] => /options 1 and 2 have the same label \(tabs\)/,
      %w[--option A --option Other] => /option 2 is labelled "Other"; other is reserved for answering outside the options/,
      ["--option", long, "--option", "B"] => /option 1's label is 41 characters; the limit is 40/,
      %w[--option 2 --option B] => /option 1's label "2" is only digits/,
      ["--option", "A\nB", "--option", "C"] => /option 1 has a newline/,
      ["--option", "A: why\nnot", "--option", "C"] => /option 1 has a newline/
    }.each do |args, message|
      code, _, err = ask(*args, "q?")
      assert_equal 66, code, args.inspect
      assert_match message, err
      assert_match(/wf: nothing was recorded\./, err)
    end
    code, _, err = ask("--option")
    assert_equal 66, code
    assert_match(/--option needs "<label>\[: <description>\]"/, err)
    assert_equal 5, count
  end

  def test_66_a_description_over_the_inline_cap
    open_turn
    code, _, err = ask("--option", "A: #{"x" * (Wf::Store::INLINE_CAP + 1)}", "--option", "B", "q?")
    assert_equal 66, code
    assert_match(/option 1's description is 4097 bytes; the limit is 4096/, err)
    assert_equal 5, count
  end

  def test_options_after_the_question_words_are_options
    open_turn
    code, out, = ask("Tabs", "or", "spaces?", "--option", "Spaces: matches the repo", "--option", "Tabs")
    assert_equal [0, "r-1:6\n"], [code, out]
    p = @store.events("r-1").last["payload"]
    assert_equal [{ "label" => "Spaces", "description" => "matches the repo" },
                  { "label" => "Tabs", "description" => nil }], p["options"]
    assert_equal "Tabs or spaces?", @store.blob(p["text_ref"])
  end

  def test_options_mixed_in_among_the_question_words
    open_turn
    assert_equal 0, ask("Tabs", "--option", "Spaces", "or", "--option", "Tabs", "spaces?").first
    p = @store.events("r-1").last["payload"]
    assert_equal %w[Spaces Tabs], p["options"].map { |o| o["label"] }
    assert_equal "Tabs or spaces?", @store.blob(p["text_ref"])
  end

  def test_double_dash_ends_the_flags_so_the_question_can_say_option
    open_turn
    assert_equal 0, ask("--option", "A", "--option", "B", "--", "Should", "I", "add", "--option", "C?").first
    p = @store.events("r-1").last["payload"]
    assert_equal %w[A B], p["options"].map { |o| o["label"] }
    assert_equal "Should I add --option C?", @store.blob(p["text_ref"])
  end

  def test_words_before_a_double_dash_stay_in_the_question
    open_turn
    assert_equal 0, ask("Why", "--", "--option", "--", "x?").first
    e = @store.events("r-1").last
    refute e["payload"].key?("options")
    assert_equal "Why --option -- x?", @store.blob(e["payload"]["text_ref"])
  end

  def test_a_trailing_option_without_a_value_is_refused
    open_turn
    code, _, err = ask("q?", "--option", "A", "--option")
    assert_equal 66, code
    assert_match(/--option needs "<label>\[: <description>\]"/, err)
    assert_equal 5, count
  end

  def test_usage_names_the_option_flag
    assert_includes Wf::CLI::USAGE, 'wf ask [--option "<label>[: <why>]"]... [text]'
  end
end
