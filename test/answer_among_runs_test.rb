# frozen_string_literal: true

require "test_helper"

# `wf answer <exit>` with no --run, among several runs: it answers the one
# run waiting on this owner, and otherwise refuses, naming the runs.
class AnswerAmongRunsTest < Minitest::Test
  include WfTestHelpers

  def setup
    @tmp = File.realpath(Dir.mktmpdir("wf-answer-among"))
    @env = { "WF_STATE_DIR" => File.join(@tmp, ".wf"), "XDG_STATE_HOME" => File.join(@tmp, "state") }
    @key = Wf::OwnerKey.init!(Wf::OwnerKey.dir(@env))
    @clock = Wf::FakeClock.new
    @store = Wf::Store.new(@env["WF_STATE_DIR"], clock: @clock)
  end

  def teardown = FileUtils.rm_rf(@tmp)

  def append(run, type, payload) = @store.append(run, type: type, author: "runner", payload: payload)

  def started(run)
    append(run, "workflow.bound", { "workflow" => "fix", "digest" => "d" })
    append(run, "run.started", { "cause" => "start" })
  end

  def owner_turn(run, step: "approve", exits: %w[approve changes], question: "Deliver it, or send it back with changes?",
                 key: @key)
    started(run)
    append(run, "principal.bound", { "role" => "owner", "key_id" => key.key_id, "public_key" => key.public_key })
    append(run, "step.entered", { "from" => nil, "to" => step, "trigger" => "start", "turn" => 0, "exits" => exits })
    append(run, "turn.started", { "role" => "owner", "turn" => 1, "prompt_ref" => @store.put_blob(question) })
    @clock.sleep(60)
  end

  def agent_turn(run)
    started(run)
    append(run, "step.entered", { "from" => nil, "to" => "build", "trigger" => "start", "turn" => 0 })
    append(run, "turn.started", { "role" => "dev", "turn" => 1 })
    @clock.sleep(60)
  end

  def blocked(run)
    agent_turn(run)
    append(run, "run.ended", { "cause" => "blocked", "reason" => "exit_blocked", "rc" => 1 })
  end

  def holding(runs, &block)
    return block.call if runs.empty?

    @store.hold_run(runs.first) { holding(runs.drop(1), &block) }
  end

  def answer(*argv, live:)
    err = StringIO.new
    code = nil
    holding(live) { code = Wf::Answer.new(env: @env, cwd: @tmp, clock: @clock).call(argv, out: StringIO.new, err: err) }
    [code, err.string]
  end

  def logs = @store.runs.to_h { |r| [r, File.read(@store.events_path(r))] }

  def test_the_one_waiting_run_among_two_live_runs_gets_the_answer
    owner_turn("r-a")
    agent_turn("r-b")
    before = File.read(@store.events_path("r-b"))
    assert_equal [0, ""], answer("approve", "ok", live: %w[r-a r-b])
    assert_equal %w[owner approve], [@store.events("r-a").last["author"], @store.events("r-a").last.dig("payload", "exit")]
    assert_equal before, File.read(@store.events_path("r-b"))
  end

  def test_two_waiting_runs_are_refused_and_listed_newest_first
    owner_turn("r-1a2b")
    owner_turn("r-3c4d", step: "checkpoint_2", exits: %w[build again stop],
                         question: "Build cycles/parallel-runs/02-answer-among-runs.md?\nMore detail.")
    before = logs
    code, err = answer("approve", "ok", live: %w[r-1a2b r-3c4d])
    assert_equal 67, code
    assert_equal <<~MSG, err
      wf: 2 runs are waiting on the owner; name one:
        wf answer --run r-3c4d build|again|stop  # checkpoint_2: Build cycles/parallel-runs/02-answer-among-runs.md?…
        wf answer --run r-1a2b approve|changes   # approve: Deliver it, or send it back with changes?
      wf: nothing was recorded.
    MSG
    assert_equal before, logs
  end

  # Today this answered (or refused) the newest run.
  def test_no_waiting_run_with_a_newer_running_or_blocked_run
    owner_turn("r-old") # not live: stale, so not waiting
    agent_turn("r-run")
    blocked("r-blk")
    before = logs
    code, err = answer("approve", "ok", live: %w[r-run])
    assert_equal 67, code
    assert_equal "wf: no run is waiting on the owner in #{@store.root}.\nwf: nothing was recorded.\n", err
    assert_equal before, logs
  end

  def test_no_runs_at_all
    code, err = answer("approve", live: [])
    assert_equal 67, code
    assert_match(/\Awf: no run is waiting on the owner in /, err)
  end

  def test_a_run_bound_to_another_key_is_not_counted
    other = Wf::OwnerKey.init!(File.join(@tmp, "other"))
    owner_turn("r-ours")
    owner_turn("r-theirs", key: other)
    before = File.read(@store.events_path("r-theirs"))
    assert_equal [0, ""], answer("approve", live: %w[r-ours r-theirs])
    assert_equal "owner", @store.events("r-ours").last["author"]
    assert_equal before, File.read(@store.events_path("r-theirs"))
  end

  def test_the_inbox_and_the_answer_choose_from_the_same_function
    owner_turn("r-1")
    agent_turn("r-2")
    owner_turn("r-3", step: "checkpoint_1", exits: %w[build stop], question: "Build it?")
    owner_turn("r-4") # not live
    holding(%w[r-1 r-2 r-3]) do
      waiting = Wf::Views.waiting_on_owner(@store)
      assert_equal %w[r-3 r-1], waiting.map(&:run)
      w = waiting.first
      assert_equal ["checkpoint_1", %w[build stop], "Build it?", @key.key_id],
                   [w.step, w.exits, w.question, w.bound_key_id]
      inbox = Wf::Views::Inbox.build(@store, owner_key_id: @key.key_id, now: @clock.now)
      assert_equal %w[r-3 r-1], inbox.select { |e| e.kind == :waiting }.map(&:run)
    end
  end
end
