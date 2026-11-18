# frozen_string_literal: true

require "test_helper"

# `wf dismiss <run> [text]`: an owner-signed run.dismissed takes a blocked run
# out of the inbox. Refusals record nothing.
class DismissTest < Minitest::Test
  def setup
    @tmp = File.realpath(Dir.mktmpdir("wf-dismiss"))
    @env = { "WF_STATE_DIR" => File.join(@tmp, ".wf"), "XDG_STATE_HOME" => File.join(@tmp, "state") }
    @key = Wf::OwnerKey.init!(Wf::OwnerKey.dir(@env))
    @clock = Wf::FakeClock.new
    @store = Wf::Store.new(@env["WF_STATE_DIR"], clock: @clock)
  end

  def teardown = FileUtils.rm_rf(@tmp)

  def append(run, type, payload) = @store.append(run, type: type, author: "runner", payload: payload)

  # ended: "blocked", "done", or nil (still running). owner: bind the key.
  def a_run(run = "r-1", ended: "blocked", owner: @key)
    append(run, "workflow.bound", { "workflow" => "fix", "digest" => "d" })
    append(run, "run.started", { "cause" => "start" })
    if owner
      append(run, "principal.bound", { "role" => "owner", "key_id" => owner.key_id, "public_key" => owner.public_key })
    end
    append(run, "step.entered", { "from" => nil, "to" => "deliver", "trigger" => "start", "turn" => 0, "script" => true })
    return unless ended

    append(run, "run.ended", ended == "blocked" ? { "cause" => "blocked", "reason" => "script_failed", "rc" => 1 } : { "cause" => "done", "rc" => 0 })
  end

  def wf(*argv, env: @env)
    out = StringIO.new
    err = StringIO.new
    code = Wf::CLI.start(argv, env: env, cwd: @tmp, out: out, err: err, clock: @clock)
    [code, out.string, err.string]
  end

  def log(run = "r-1") = File.binread(@store.events_path(run))

  def assert_refused(code, message, *argv, run: "r-1", env: @env)
    before = File.exist?(@store.events_path(run)) ? log(run) : nil
    got = wf("dismiss", *argv, env: env)
    assert_equal [code, ""], got.first(2)
    assert_equal "#{message}\nwf: nothing was recorded.\n", got[2]
    after = File.exist?(@store.events_path(run)) ? log(run) : nil
    before.nil? ? assert_nil(after) : assert_equal(before, after)
  end

  def test_dismissing_a_blocked_run_signs_one_event_and_drops_it_from_the_inbox
    a_run
    before = wf("inbox")
    assert_equal [1, "blocked  r-1  deliver  script_failed\n"], before.first(2)

    code, out, = wf("dismiss", "r-1", "delivered", "by", "hand")
    assert_equal [0, "r-1:6\n"], [code, out]
    e = @store.events("r-1").last
    assert_equal ["run.dismissed", "owner", { "note_ref" => @store.put_blob("delivered by hand") }],
                 [e["type"], e["author"], e["payload"]]
    assert_equal Set[6], Wf::Signatures.verified(@store.events("r-1"))

    assert_equal [0, "nothing needs you\n"], wf("inbox").first(2)
    status = wf("status", "r-1")[1]
    assert_includes status, "state:    blocked\n"
    assert_includes status, "blocked:  script_failed\n"
  end

  def test_the_note_is_optional
    a_run
    assert_equal 0, wf("dismiss", "r-1").first
    assert_equal({ "note_ref" => "" }, @store.events("r-1").last["payload"])
  end

  def test_it_works_while_another_run_holds_the_lock
    a_run
    a_run("r-2", ended: nil)
    @store.with_run_lock do
      @store.claim("r-2")
      assert_equal 0, wf("dismiss", "r-1", "ok").first
    end
    assert_equal "run.dismissed", @store.events("r-1").last["type"]
  end

  def test_refusals_record_nothing
    assert_refused 64, "usage: wf dismiss <run> [text]"
    assert_refused 67, "wf: no run r-9 in #{@store.root}.", "r-9", run: "r-9"

    a_run("r-live", ended: nil)
    @store.with_run_lock do
      @store.claim("r-live")
      assert_refused 67, "wf: run r-live is running, not blocked; only a blocked run can be dismissed.", "r-live", run: "r-live"
    end
    assert_refused 67, "wf: run r-live is stale, not blocked; only a blocked run can be dismissed.", "r-live", run: "r-live"

    a_run("r-done", ended: "done")
    assert_refused 67, "wf: run r-done is done, not blocked; only a blocked run can be dismissed.", "r-done", run: "r-done"

    a_run("r-free", owner: nil)
    assert_refused 67, "wf: run r-free has no owner key bound, so a dismissal could not be verified.", "r-free", run: "r-free"

    other = Wf::OwnerKey.init!(File.join(@tmp, "other-key"))
    a_run("r-other", owner: other)
    assert_refused 65, "wf: your owner key #{@key.key_id} is not the key bound to run r-other (#{other.key_id}).",
                   "r-other", run: "r-other"

    a_run
    assert_equal 0, wf("dismiss", "r-1").first
    assert_refused 67, "wf: run r-1 was already dismissed at #6.", "r-1"

    no_key = @env.merge("XDG_STATE_HOME" => File.join(@tmp, "nobody"))
    assert_refused 64, "wf: there is no owner key. Run: wf owner init", "r-1", env: no_key
  end

  def test_an_agent_may_not_dismiss
    a_run
    assert_refused 64, "wf: wf dismiss is for the owner, not an agent (WF_ROLE is set).", "r-1",
                   env: @env.merge("WF_ROLE" => "dev")
  end

  def test_usage_lists_it
    assert_includes Wf::CLI::USAGE, "wf dismiss <run> [text]"
  end
end
