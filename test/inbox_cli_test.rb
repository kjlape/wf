# frozen_string_literal: true

require "test_helper"

# `wf inbox`: the inbox as plain text; exit 0 when empty, 1 when not.
class InboxCLITest < Minitest::Test
  def setup
    @tmp = File.realpath(Dir.mktmpdir("wf-inbox-cli"))
    @env = { "WF_STATE_DIR" => File.join(@tmp, ".wf"), "XDG_STATE_HOME" => File.join(@tmp, "state") }
    @key = Wf::OwnerKey.init!(Wf::OwnerKey.dir(@env))
    @clock = Wf::FakeClock.new
    @store = Wf::Store.new(@env["WF_STATE_DIR"], clock: @clock)
  end

  def teardown = FileUtils.rm_rf(@tmp)

  def append(run, type, payload) = @store.append(run, type: type, author: "runner", payload: payload)

  def inbox(live: true, env: @env)
    out = StringIO.new
    err = StringIO.new
    go = -> { Wf::CLI.start(["inbox"], env: env, cwd: @tmp, out: out, err: err, clock: @clock) }
    code = live ? @store.with_run_lock(&go) : go.call
    [code, out.string, err.string]
  end

  def owner_turn(run, key_id: @key.key_id)
    append(run, "workflow.bound", { "workflow" => "fix", "digest" => "d" })
    append(run, "run.started", { "cause" => "start" })
    append(run, "principal.bound", { "role" => "owner", "key_id" => key_id, "public_key" => @key.public_key })
    append(run, "step.entered", { "from" => nil, "to" => "approve", "exits" => %w[approve changes] })
    append(run, "turn.started", { "role" => "owner", "turn" => 1,
                                  "prompt_ref" => @store.put_blob("Merge it, or send it back with changes?\n") })
  end

  def blocked(run)
    append(run, "workflow.bound", { "workflow" => "deliver", "digest" => "d" })
    append(run, "run.started", { "cause" => "start" })
    append(run, "step.entered", { "from" => nil, "to" => "deliver", "exits" => %w[done escalate], "script" => true })
    append(run, "step.reported", { "step" => "deliver", "exit" => "escalate",
                                   "text_ref" => @store.put_blob("not delivered: the gate: bin/test\n") })
    append(run, "run.ended", { "cause" => "blocked", "reason" => "exit_escalate", "rc" => 1 })
  end

  def test_empty_inbox_exits_0
    assert_equal [0, "nothing needs you\n", ""], inbox(live: false)
  end

  def test_waiting_and_blocked_entries_exit_1
    blocked("r-777e")
    @clock.sleep(60)
    owner_turn("r-3f2a")
    @clock.sleep(240)
    code, out, = inbox
    assert_equal 1, code
    assert_equal <<~TEXT, out
      waiting  r-3f2a  approve  (4m)  Merge it, or send it back with changes?
               answer: wf answer --run r-3f2a approve|changes "<text>"
      blocked  r-777e  deliver  exit_escalate
               not delivered: the gate: bin/test
    TEXT
  end

  def test_a_read_only_entry_says_whose_it_is_instead_of_how_to_answer
    owner_turn("r-1", key_id: "someone-else")
    _, out, = inbox
    assert_equal <<~TEXT, out
      waiting  r-1  approve  (0s)  Merge it, or send it back with changes?
               read-only: bound to owner key someone-else, not yours (#{@key.key_id})
    TEXT
  end

  def test_a_stale_run_says_no_runner_holds_it
    owner_turn("r-1")
    code, out, = inbox(live: false)
    assert_equal 1, code
    assert_equal <<~TEXT, out
      stale    r-1  approve  no live runner
               the runner died; nothing will happen until you act
    TEXT
  end

  def test_multi_line_text_is_indented
    append("r-1", "workflow.bound", { "workflow" => "deliver", "digest" => "d" })
    append("r-1", "run.started", { "cause" => "start" })
    append("r-1", "step.entered", { "from" => nil, "to" => "deliver", "script" => true })
    append("r-1", "step.reported", { "step" => "deliver", "exit" => "blocked", "text_ref" => @store.put_blob("one\ntwo\n") })
    append("r-1", "run.ended", { "cause" => "blocked", "reason" => "exit_blocked", "rc" => 1 })
    assert_equal "blocked  r-1  deliver  exit_blocked\n         one\n         two\n", inbox[1]
  end

  def test_works_without_an_owner_key
    owner_turn("r-1")
    code, out, = inbox(env: @env.merge("XDG_STATE_HOME" => File.join(@tmp, "nobody")))
    assert_equal 1, code
    assert_match(/read-only: bound to owner key #{@key.key_id}; you have no owner key \(wf owner init\)/, out)
  end
end
