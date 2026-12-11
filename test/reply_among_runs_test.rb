# frozen_string_literal: true

require "test_helper"

# `wf reply <text>` with no --run (cycle ask-the-owner 02): it answers the one
# open question bound to this owner's key, and otherwise refuses, naming the runs.
class ReplyAmongRunsTest < Minitest::Test
  def setup
    @tmp = File.realpath(Dir.mktmpdir("wf-reply-among"))
    @env = { "WF_STATE_DIR" => File.join(@tmp, ".wf"), "XDG_STATE_HOME" => File.join(@tmp, "state") }
    @key = Wf::OwnerKey.init!(Wf::OwnerKey.dir(@env))
    @clock = Wf::FakeClock.new
    @store = Wf::Store.new(@env["WF_STATE_DIR"], clock: @clock)
  end

  def teardown = FileUtils.rm_rf(@tmp)

  def append(run, type, payload, author: "runner") = @store.append(run, type: type, author: author, payload: payload)

  def turn(run, step: "build")
    append(run, "workflow.bound", { "workflow" => "fix", "digest" => "d" })
    append(run, "run.started", { "cause" => "start" })
    append(run, "principal.bound", { "role" => "owner", "key_id" => @key.key_id, "public_key" => @key.public_key })
    append(run, "step.entered", { "from" => nil, "to" => step, "trigger" => "start", "turn" => 0, "script" => false })
    append(run, "turn.started", { "role" => "dev", "turn" => 1 })
  end

  def ask(run, text, step: "build", options: nil)
    payload = { "step" => step, "turn" => 1, "text_ref" => @store.put_blob(text) }
    payload["options"] = options if options
    append(run, "question.asked", payload, author: "agent:#{run}/dev")
    @clock.sleep(60)
  end

  def holding(runs, &block)
    return block.call if runs.empty?

    @store.hold_run(runs.first) { holding(runs.drop(1), &block) }
  end

  def reply(*argv, live:)
    err = StringIO.new
    code = nil
    holding(live) { code = Wf::Reply.new(env: @env, cwd: @tmp, clock: @clock).call(argv, out: StringIO.new, err: err) }
    [code, err.string]
  end

  def sizes = %w[r-a r-b].map { |r| @store.events(r).size }

  def test_the_one_question_among_two_live_runs
    turn("r-a")
    ask("r-a", "Use tabs or spaces?")
    turn("r-b")
    @clock.sleep(60)
    assert_equal [0, ""], reply("Spaces.", live: %w[r-a r-b])
    assert_equal "question.answered", @store.events("r-a").last["type"]
    assert_equal 5, @store.events("r-b").size
  end

  def test_two_questions_are_refused_with_both_listed
    turn("r-a")
    ask("r-a", "Use tabs or spaces?\nmore")
    turn("r-b", step: "build_2")
    ask("r-b", "Should 03 keep the old flag?", step: "build_2")
    before = sizes
    code, err = reply("Spaces.", live: %w[r-a r-b])
    assert_equal 67, code
    assert_equal <<~TEXT, err
      wf: 2 runs have a question for the owner; name one:
        wf reply --run r-b "<text>"  # build_2, dev: Should 03 keep the old flag?
        wf reply --run r-a "<text>"  # build, dev: Use tabs or spaces?…
      wf: nothing was recorded.
    TEXT
    assert_equal before, sizes
  end

  def test_none_is_refused
    turn("r-a")
    code, err = reply("Spaces.", live: %w[r-a])
    assert_equal 67, code
    assert_includes err, "wf: no run has a question for the owner in #{@store.root}."
  end

  def test_a_question_in_a_dead_run_is_not_picked
    turn("r-a")
    ask("r-a", "x")
    assert_equal 67, reply("Spaces.", live: []).first
  end

  # Cycle structured-questions 02, owner decision 10: a question with options
  # lists the --pick command and, under it, the plain reply.
  def test_a_question_with_options_lists_pick_then_a_plain_reply
    turn("r-a")
    ask("r-a", "Use tabs or spaces?")
    turn("r-b", step: "build_2")
    ask("r-b", "Which name?", step: "build_2",
                              options: [{ "label" => "Keep", "description" => nil }, { "label" => "Rename", "description" => nil }])
    code, err = reply("--pick", "1", live: %w[r-a r-b])
    assert_equal 67, code
    assert_equal <<~TEXT, err
      wf: 2 runs have a question for the owner; name one:
        wf reply --run r-b --pick <n> ["<note>"]  # build_2, dev: Which name?
            or: wf reply --run r-b "<text>"
        wf reply --run r-a "<text>"               # build, dev: Use tabs or spaces?
      wf: nothing was recorded.
    TEXT
    assert_equal 0, reply("--run", "r-b", "--pick", "rename", live: %w[r-a r-b]).first
    assert_equal "Rename", @store.events("r-b").last.dig("payload", "pick")
  end
end
