# frozen_string_literal: true

require "test_helper"

# `wf show` and `wf status` print a run's open question (cycle ask-the-owner 01).
class QuestionShowTest < Minitest::Test
  def setup
    @tmp = File.realpath(Dir.mktmpdir("wf-question-show"))
    @env = { "WF_STATE_DIR" => File.join(@tmp, ".wf"), "XDG_STATE_HOME" => File.join(@tmp, "state") }
    @clock = Wf::FakeClock.new
    @store = Wf::Store.new(@env["WF_STATE_DIR"], clock: @clock)
    @key = Wf::OwnerKey.init!(Wf::OwnerKey.dir(@env))
  end

  def teardown = FileUtils.rm_rf(@tmp)

  def append(type, payload, author: "runner") = @store.append("r-1", type: type, author: author, payload: payload)

  def asked(options: nil)
    append("workflow.bound", { "workflow" => "fix", "digest" => "d" })
    append("run.started", { "cause" => "start" })
    append("principal.bound", { "role" => "owner", "key_id" => @key.key_id, "public_key" => @key.public_key })
    append("step.entered", { "from" => nil, "to" => "build", "trigger" => "start" })
    append("turn.started", { "role" => "dev", "turn" => 1 })
    payload = { "step" => "build", "turn" => 1, "text_ref" => @store.put_blob("Tabs or spaces?\nOr both?") }
    payload["options"] = options if options
    append("question.asked", payload, author: "agent:r-1/dev")
  end

  def cli(*argv)
    out = StringIO.new
    Wf::CLI.start(argv, env: @env, cwd: @tmp, out: out, err: StringIO.new, clock: @clock)
    out.string
  end

  def reply(text: "Spaces.", pick: nil, via: nil)
    @store.hold_run("r-1") do
      Wf::Actions::Reply.call(store: @store, run: "r-1", text: text, key: @key, pick: pick, via: via)
    end
  end

  OPTIONS = [{ "label" => "Spaces", "description" => "matches the repo" }, { "label" => "Tabs", "description" => nil }].freeze

  def test_an_open_question
    asked
    %w[show status].each do |cmd|
      assert_includes cli(cmd, "r-1"), "asked:    dev: Tabs or spaces? (#6)\n", cmd
    end
  end

  def test_answered_then_delivered
    asked
    reply
    %w[show status].each do |cmd|
      assert_includes cli(cmd, "r-1"), "asked:    dev: Tabs or spaces? (#6), answered, not yet delivered\n", cmd
    end
    append("question.delivered", { "question" => "r-1:6" })
    %w[show status].each do |cmd|
      assert_includes cli(cmd, "r-1"), "asked:    dev: Tabs or spaces? (#6), delivered\n", cmd
    end
  end

  def test_wf_show_puts_the_question_under_its_step_row
    asked
    out = cli("show", "r-1")
    assert_match(/^  build  dev  start  open .*\n    asked: Tabs or spaces\?…\n/, out)
    reply
    assert_includes cli("show", "r-1"), "    asked: Tabs or spaces?…  answered\n"
    append("question.delivered", { "question" => "r-1:6" })
    assert_includes cli("show", "r-1"), "    asked: Tabs or spaces?…  delivered\n"
  end

  def test_wf_show_numbers_the_options_under_the_question_row_and_status_is_unchanged
    asked(options: [{ "label" => "Spaces", "description" => "matches the repo" }, { "label" => "Tabs", "description" => nil }])
    assert_includes cli("show", "r-1"), "    asked: Tabs or spaces?…\n      1. Spaces — matches the repo\n      2. Tabs\n"
    status = cli("status", "r-1")
    assert_includes status, "asked:    dev: Tabs or spaces? (#6)\n"
    refute_includes status, "Spaces"
  end

  def test_a_closed_question_is_not_shown
    asked
    append("step.entered", { "from" => "build", "to" => "review", "trigger" => "done" })
    %w[show status].each { |cmd| refute_includes cli(cmd, "r-1"), "asked:", cmd }
  end

  # Cycle structured-questions 02, owner decision 11.
  def test_a_pick_shows_on_the_question_row_and_the_asked_line
    asked(options: OPTIONS)
    reply(text: "", pick: 2)
    assert_includes cli("show", "r-1"), "    asked: Tabs or spaces?…  answered  picked: Tabs\n      1. Spaces"
    assert_includes cli("status", "r-1"), "asked:    dev: Tabs or spaces? (#6), answered, not yet delivered, picked: Tabs\n"
    append("question.delivered", { "question" => "r-1:6" })
    assert_includes cli("show", "r-1"), "    asked: Tabs or spaces?…  delivered  picked: Tabs\n"
    %w[show status].each do |cmd|
      assert_includes cli(cmd, "r-1"), "asked:    dev: Tabs or spaces? (#6), delivered, picked: Tabs\n", cmd
    end
  end

  def test_a_plain_reply_to_a_question_with_options_is_picked_other
    asked(options: OPTIONS)
    reply(text: "Neither.")
    assert_includes cli("show", "r-1"), "    asked: Tabs or spaces?…  answered  picked: other\n"
    assert_includes cli("status", "r-1"), "(#6), answered, not yet delivered, picked: other\n"
  end

  def test_an_open_question_with_options_and_a_reply_without_options_show_no_pick
    asked(options: OPTIONS)
    refute_includes cli("show", "r-1"), "picked:"
    FileUtils.rm_rf(@store.root)
    asked
    reply
    %w[show status].each { |cmd| refute_includes cli(cmd, "r-1"), "picked:", cmd }
  end

  # Cycle inbox-hooks 04: an answer given through a hook says where it came from.
  VIA = { hook: "github", author: "octocat", url: "https://example.test/1" }.freeze

  def test_via_shows_on_the_question_row_and_the_asked_line
    asked(options: OPTIONS)
    reply(text: "", pick: 1, via: VIA)
    assert_includes cli("show", "r-1"), "    asked: Tabs or spaces?…  answered  picked: Spaces  via github (octocat)
"
    append("question.delivered", { "question" => "r-1:6" })
    %w[show status].each do |cmd|
      assert_includes cli(cmd, "r-1"), "asked:    dev: Tabs or spaces? (#6), delivered, picked: Spaces, via github (octocat)
", cmd
    end
  end

  def test_via_without_a_pick_follows_the_answer_state
    asked
    reply(via: VIA)
    assert_includes cli("show", "r-1"), "    asked: Tabs or spaces?…  answered  via github (octocat)
"
    assert_includes cli("status", "r-1"), "(#6), answered, not yet delivered, via github (octocat)
"
  end

  def test_no_via_without_one
    asked(options: OPTIONS)
    reply(text: "", pick: 1)
    %w[show status].each { |cmd| refute_includes cli(cmd, "r-1"), "via", cmd }
  end
end
