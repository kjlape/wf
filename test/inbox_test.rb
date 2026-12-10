# frozen_string_literal: true

require "test_helper"

# Wf::Views::Inbox.build: what needs the owner, across the runs in a state directory.
# Hand-written logs; the clock is injected, the store's liveness is real.
class InboxTest < Minitest::Test
  include WfTestHelpers

  def setup
    @tmp = File.realpath(Dir.mktmpdir("wf-inbox"))
    @env = { "WF_STATE_DIR" => File.join(@tmp, ".wf"), "XDG_STATE_HOME" => File.join(@tmp, "state") }
    @key = Wf::OwnerKey.init!(Wf::OwnerKey.dir(@env))
    @clock = Wf::FakeClock.new
    @store = Wf::Store.new(@env["WF_STATE_DIR"], clock: @clock)
  end

  def teardown = FileUtils.rm_rf(@tmp)

  def append(run, type, payload) = @store.append(run, type: type, author: "runner", payload: payload)

  def started(run, workflow: "fix")
    append(run, "workflow.bound", { "workflow" => workflow, "digest" => "d" })
    append(run, "run.started", { "cause" => "start" })
  end

  def enter(run, to, exits: %w[done blocked], from: nil, script: false)
    append(run, "step.entered", { "from" => from, "to" => to, "trigger" => "start", "turn" => 0, "exits" => exits, "script" => script })
  end

  def owner_turn(run, key_id: @key.key_id, question: "Merge it, or send it back with changes?")
    started(run)
    append(run, "principal.bound", { "role" => "owner", "key_id" => key_id, "public_key" => @key.public_key })
    enter(run, "approve", exits: %w[approve changes])
    append(run, "turn.started", { "role" => "owner", "turn" => 1, "round" => 0,
                                  "prompt_ref" => @store.put_blob(question) })
  end

  def blocked(run, reason: "exit_escalate", text: "not delivered: the change touches the gate")
    started(run, workflow: "deliver")
    enter(run, "deliver", script: true)
    append(run, "step.reported", { "step" => "deliver", "exit" => "escalate", "text_ref" => @store.put_blob(text) })
    append(run, "run.ended", { "cause" => "blocked", "reason" => reason, "rc" => 1 })
  end

  def done(run)
    started(run)
    enter(run, "build")
    append(run, "run.ended", { "cause" => "done", "rc" => 0 })
  end

  def agent_turn(run)
    started(run)
    enter(run, "build")
    append(run, "turn.started", { "role" => "dev", "turn" => 1, "round" => 0, "prompt_ref" => @store.put_blob("Build it.") })
  end

  # live: true holds the lock for r-1; a run id holds it for that run.
  def build(live: true, key_id: @key.key_id)
    go = -> { Wf::Views::Inbox.build(@store, owner_key_id: key_id, now: @clock.now) }
    live ? @store.hold_run(live == true ? "r-1" : live) { go.call } : go.call
  end

  def test_an_open_owner_turn_is_waiting
    owner_turn("r-1")
    @clock.sleep(240)
    entry, = build
    assert_equal [:waiting, "r-1", "approve", "Merge it, or send it back with changes?", %w[approve changes], 240, false],
                 [entry.kind, entry.run, entry.step, entry.question, entry.exits, entry.waiting, entry.read_only]
  end

  def test_a_run_bound_to_another_key_is_listed_read_only
    other = Wf::OwnerKey.init!(File.join(@tmp, "other"))
    owner_turn("r-1", key_id: other.key_id)
    entry, = build
    assert_equal [:waiting, true], [entry.kind, entry.read_only]
  end

  def test_without_an_owner_key_every_waiting_run_is_read_only
    owner_turn("r-1")
    assert build(key_id: nil).first.read_only
  end

  def test_a_blocked_run_shows_its_reason_and_last_result
    blocked("r-1")
    entry, = build
    assert_equal [:blocked, "r-1", "deliver", "exit_escalate", "not delivered: the change touches the gate"],
                 [entry.kind, entry.run, entry.step, entry.reason, entry.text]
  end

  def test_a_halted_run_shows_the_halt_message_in_place_of_the_last_result
    started("r-1")
    enter("r-1", "build")
    append("r-1", "turn.started", { "role" => "dev", "turn" => 1, "round" => 0, "prompt_ref" => @store.put_blob("Build it.") })
    append("r-1", "step.reported", { "step" => "build", "exit" => "done", "text_ref" => @store.put_blob("built") })
    append("r-1", "run.ended", { "cause" => "blocked", "reason" => "halted", "message" => "3 rounds; over to you", "rc" => 1 })
    entry, = build
    assert_equal [:blocked, "halted", "3 rounds; over to you"], [entry.kind, entry.reason, entry.text]
    assert_includes Wf::Views::Inbox.render([entry], owner_key_id: @key.key_id, now: @clock.now), "3 rounds; over to you"
  end

  def test_a_run_stopped_by_the_step_cap_shows_its_message
    started("r-1")
    enter("r-1", "build")
    msg = "step build would be entered a 6th time (max_step_entries 5)"
    append("r-1", "run.ended", { "cause" => "blocked", "reason" => "step_limit", "message" => msg, "rc" => 1 })
    entry, = build
    assert_equal [:blocked, "step_limit", msg], [entry.kind, entry.reason, entry.text]
    assert_includes Wf::Views::Inbox.render([entry], owner_key_id: @key.key_id, now: @clock.now), msg
  end

  def test_a_blocked_run_without_a_result_has_no_text
    started("r-1")
    enter("r-1", "build")
    append("r-1", "run.ended", { "cause" => "blocked", "reason" => "no_result", "rc" => 1 })
    entry, = build
    assert_equal [:blocked, "no_result", nil], [entry.kind, entry.reason, entry.text]
  end

  def test_a_running_run_with_no_live_runner_is_stale
    agent_turn("r-1")
    last = @store.events("r-1").last["ts"]
    @clock.sleep(7200)
    entry, = build(live: false)
    assert_equal [:stale, "r-1", "build", last], [entry.kind, entry.run, entry.step, entry.last_event_at]
  end

  def test_an_owner_turn_with_no_live_runner_is_stale_not_waiting
    owner_turn("r-1")
    assert_equal [:stale], build(live: false).map(&:kind)
  end

  # The lock names the live run; a running run it does not name lost its
  # runner without a run.ended.
  def test_a_crashed_run_is_stale_while_another_run_holds_the_lock
    owner_turn("r-a")
    @clock.sleep(60)
    owner_turn("r-b")
    assert_equal [[:waiting, "r-b"], [:stale, "r-a"]], build(live: "r-b").map { |e| [e.kind, e.run] }
  end

  def test_the_lock_not_the_newest_run_decides_which_run_is_live
    owner_turn("r-a")
    @clock.sleep(60)
    owner_turn("r-b")
    assert_equal [[:stale, "r-b"], [:waiting, "r-a"]], build(live: "r-a").map { |e| [e.kind, e.run] }
  end

  # A runner from before per-run locks holds <state>/lock; one that has not
  # named its run there makes no run live.
  def test_an_old_directory_lock_that_names_no_run_leaves_every_run_stale
    owner_turn("r-1")
    entries = File.open(@store.lock_path, File::RDWR | File::CREAT) do |f|
      f.flock(File::LOCK_EX)
      Wf::Views::Inbox.build(@store, owner_key_id: @key.key_id, now: @clock.now)
    end
    assert_equal [:stale], entries.map(&:kind)
  end

  def test_an_ended_newer_run_does_not_make_an_older_running_run_stale
    owner_turn("r-old")
    @clock.sleep(60)
    done("r-new")
    assert_equal [[:waiting, "r-old"]], build(live: "r-old").map { |e| [e.kind, e.run] }
  end

  def test_a_missing_blob_does_not_hide_other_entries
    blocked("r-a")
    @clock.sleep(60)
    started("r-b")
    enter("r-b", "deliver", script: true)
    append("r-b", "step.reported", { "step" => "deliver", "exit" => "blocked", "text_ref" => "0" * 64 })
    append("r-b", "run.ended", { "cause" => "blocked", "reason" => "exit_blocked", "rc" => 1 })
    assert_equal [["r-b", "(blob #{"0" * 64} missing)"], ["r-a", "not delivered: the change touches the gate"]],
                 build.map { |e| [e.run, e.text] }
  end

  def test_done_runs_and_agent_turns_are_not_listed
    done("r-1")
    agent_turn("r-2")
    assert_equal [], build(live: "r-2")
  end

  def test_an_answered_owner_turn_is_not_waiting
    owner_turn("r-1")
    Wf::Answer.new(env: @env, cwd: @tmp, clock: @clock)
              .then { |a| @store.hold_run("r-1") { a.call(%w[approve ok], out: StringIO.new, err: StringIO.new) } }
    assert_equal [], build
  end

  def test_an_unsigned_owner_report_does_not_close_the_turn
    owner_turn("r-1")
    @store.append("r-1", type: "step.reported", author: "owner",
                         payload: { "step" => "approve", "exit" => "approve", "text_ref" => @store.put_blob("x") })
    assert_equal [:waiting], build.map(&:kind)
  end

  def test_newest_run_first
    blocked("r-a")
    @clock.sleep(60)
    owner_turn("r-b")
    assert_equal %w[r-b r-a], build(live: "r-b").map(&:run)
  end

  def test_an_empty_state_directory_is_an_empty_inbox
    assert_equal [], build(live: false)
  end
  # Cycle daemon 02: paused runs (D4), from hand-written logs; nothing writes
  # these events yet.
  def paused(run, why: "maintenance", waiting: nil)
    append(run, "run.paused", { "by" => "owner", "why" => why, "stop" => "s-1a2b", "waiting" => waiting })
  end

  def render(entries) = Wf::Views::Inbox.render(entries, owner_key_id: @key.key_id, now: @clock.now)

  def test_a_paused_run_is_a_paused_entry_with_when_and_why_not_stale
    agent_turn("r-1")
    paused("r-1")
    at = @store.events("r-1").last["ts"]
    entries = build(live: false)
    assert_equal [[:paused, "r-1", "build", at, "maintenance", nil]],
                 entries.map { |e| [e.kind, e.run, e.step, e.paused_at, e.why, e.waiting] }
    in_utc do
      assert_equal "paused   r-1  build  2026-11-16 22:00 by the owner (maintenance); wf daemon resume r-1\n",
                   render(entries)
    end
  end

  def test_a_paused_owner_step_says_it_waits_on_the_owner
    owner_turn("r-1")
    paused("r-1", why: nil, waiting: "owner")
    entries = build(live: false)
    assert_equal [[:paused, "owner"]], entries.map { |e| [e.kind, e.waiting] }
    in_utc do
      assert_equal "paused   r-1  approve  2026-11-16 22:00 by the owner (waiting on the owner); wf daemon resume r-1\n",
                   render(entries)
    end
  end

  def test_a_stale_run_the_daemon_did_not_resume_says_why
    agent_turn("r-1")
    append("r-1", "run.not_resumed", { "by" => "daemon", "cause" => "recover", "reason" => "herdr is not running" })
    entry, = build(live: false)
    assert_equal [:stale, "herdr is not running"], [entry.kind, entry.not_resumed]
    assert_equal "#{" " * 9}not resumed: herdr is not running\n", render([entry]).lines.last
  end

  def test_a_paused_run_not_resumed_after_a_restart_says_why
    agent_turn("r-1")
    paused("r-1")
    append("r-1", "run.not_resumed", { "by" => "daemon", "cause" => "restart", "reason" => "the workflow changed" })
    entry, = build(live: false)
    assert_equal [:paused, "the workflow changed"], [entry.kind, entry.not_resumed]
    assert_equal "#{" " * 9}not resumed: the workflow changed\n", render([entry]).lines.last
  end

  def test_a_resumed_run_is_no_longer_paused
    agent_turn("r-1")
    paused("r-1")
    append("r-1", "run.resumed", { "by" => "owner", "paused_seq" => 5 })
    append("r-1", "run.started", { "cause" => "resume" })
    assert_equal [], build
  end

  # held: the [root, run] pairs the daemon holds (Views.in_terminal?).
  def test_a_waiting_run_the_daemon_does_not_hold_is_in_a_terminal
    owner_turn("r-1")
    go = ->(held) { Wf::Views::Inbox.build(@store, owner_key_id: @key.key_id, now: @clock.now, held: held) }
    assert_equal [[:waiting, true]], @store.hold_run("r-1") { go.call(Set.new) }.map { |e| [e.kind, e.terminal] }
    assert_equal [[:waiting, false]],
                 @store.hold_run("r-1") { go.call(Set[[@store.root, "r-1"]]) }.map { |e| [e.kind, e.terminal] }
    assert_equal [[:waiting, false]], @store.hold_run("r-1") { go.call(nil) }.map { |e| [e.kind, e.terminal] }
  end

  def test_stale_paused_and_blocked_entries_are_never_in_a_terminal
    agent_turn("r-1")
    blocked("r-2")
    started("r-3")
    enter("r-3", "build")
    append("r-3", "run.paused", { "by" => "owner", "why" => nil, "stop" => "s-1a2b", "waiting" => nil })
    entries = Wf::Views::Inbox.build(@store, owner_key_id: @key.key_id, now: @clock.now, held: Set.new)
    assert_equal [[:paused, false], [:blocked, false], [:stale, false]], entries.map { |e| [e.kind, !!e.terminal] }
  end

  def test_wf_inbox_prints_the_tag_before_the_question
    owner_turn("r-1")
    @clock.sleep(240)
    entries = @store.hold_run("r-1") do
      Wf::Views::Inbox.build(@store, owner_key_id: @key.key_id, now: @clock.now, held: Set.new)
    end
    assert_equal "waiting  r-1  approve  (4m)  [in a terminal]  Merge it, or send it back with changes?\n",
                 render(entries).lines.first
  end
end
