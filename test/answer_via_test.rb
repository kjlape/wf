# frozen_string_literal: true

require "test_helper"

# Wf::Actions::Answer.call(via:, turn:): an answer to an owner step given
# through a hook says which hook and which remote person gave it (cycle
# trust-and-step-hooks 03), signed as any answer. turn ties it to one visit
# to the step: it is never recorded on another.
class AnswerViaTest < Minitest::Test
  include WfTestHelpers

  VIA = { hook: "github", author: "octocat", url: "https://example.test/1" }.freeze
  TURN = "r-1:5" # the first visit's turn.started

  def setup
    @tmp = File.realpath(Dir.mktmpdir("wf-answer-via"))
    @env = { "WF_STATE_DIR" => File.join(@tmp, ".wf"), "XDG_STATE_HOME" => File.join(@tmp, "state") }
    @key = Wf::OwnerKey.init!(Wf::OwnerKey.dir(@env))
    @store = Wf::Store.new(@env["WF_STATE_DIR"], clock: Wf::FakeClock.new)
    append("workflow.bound", { "workflow" => "fix", "digest" => "d" })
    append("run.started", { "cause" => "start" })
    append("principal.bound", { "role" => "owner", "key_id" => @key.key_id, "public_key" => @key.public_key })
    enter("approve", from: nil)
  end

  def teardown = FileUtils.rm_rf(@tmp)

  def append(type, payload, author: "runner") = @store.append("r-1", type: type, author: author, payload: payload)

  # The run enters an owner step: its step.entered and turn.started.
  def enter(step, from: "approve")
    append("step.entered", { "from" => from, "to" => step, "trigger" => "start", "turn" => 0,
                             "exits" => %w[approve changes blocked] })
    append("turn.started", { "role" => "owner", "turn" => 1 })
  end

  # The run takes the open step's answer and comes back to the same step.
  def come_back
    append("turn.ended", { "role" => "owner", "turn" => 1, "outcome" => "reported" })
    enter("approve")
  end

  def act(store: @store, live: true, **opts)
    call = -> { Wf::Actions::Answer.call(store: store, run: "r-1", exit: "approve", text: "ok", key: @key, **opts) }
    live ? @store.hold_run("r-1") { call.call } : call.call
  end

  def events = @store.events("r-1")
  def last = events.last
  def state = Wf::Signatures.project(events)

  def assert_ok(result) = assert_instance_of(Wf::Actions::Answer::Ok, result, result.inspect)

  def assert_refused(code, message, before = events.size)
    result = yield
    assert_instance_of Wf::Actions::Answer::Rejected, result
    assert_equal [code, "wf: #{message}\nwf: nothing was recorded."], [result.code, result.message]
    assert_equal before, events.size
  end

  def test_an_answer_with_via_signs_it
    assert_ok act(via: VIA)
    assert_equal({ "step" => "approve", "exit" => "approve", "text_ref" => Digest::SHA256.hexdigest("ok"),
                   "via" => { "hook" => "github", "author" => "octocat", "url" => "https://example.test/1" } }, last["payload"])
    assert_equal ["owner", @key.key_id], [last["author"], last["key_id"]]
    assert_includes Wf::Signatures.verified(events), last["seq"]
    forged = JSON.parse(JSON.generate(last)).tap { |e| e["payload"]["via"]["author"] = "someone" }
    assert_empty Wf::Signatures.verified([*events[0..-2], forged])
    assert_equal({ hook: "github", author: "octocat", url: "https://example.test/1" }, state.report["via"])
    assert_empty state.anomalies
  end

  def test_an_answer_without_via_writes_todays_payload
    assert_ok act
    assert_equal %w[step exit text_ref], last["payload"].keys
    refute state.report.key?("via")
  end

  def test_a_via_without_a_hook_or_an_author_is_refused
    [{ author: "octocat" }, { hook: "github", author: " " }, "github"].each do |via|
      assert_refused(66, "the answer's via needs a hook and an author.") { act(via: via) }
    end
    assert_refused(66, "the answer's via url is not a string.") { act(via: VIA.merge(url: 3)) }
  end

  # -- turn: the visit the answer is for (a hook's answer, given a while ago) --

  def assert_not_waiting(step = "approve", turn: TURN, before: events.size, **opts)
    assert_refused(67, "step #{step} is no longer waiting for that answer in run r-1.", before) { act(turn: turn, **opts) }
  end

  def test_an_answer_for_the_open_visit_is_taken
    assert_ok act(turn: TURN, via: VIA)
    assert_equal %w[exit step text_ref via], last["payload"].keys.sort, "the visit is not recorded"
    assert_equal "approve", state.report["exit"]
  end

  def test_an_answer_for_an_earlier_visit_is_refused
    assert_ok act(turn: TURN)
    come_back
    assert_not_waiting
    assert_ok act(turn: last["id"])
  end

  def test_an_answer_for_a_visit_already_answered_is_refused
    assert_ok act
    assert_not_waiting
    append("turn.ended", { "role" => "owner", "turn" => 1, "outcome" => "reported" })
    assert_not_waiting
  end

  def test_a_refusal_names_the_visits_step_not_the_one_the_run_is_in
    act
    enter("deliver")
    assert_not_waiting "approve"
  end

  def test_an_answer_for_a_visit_whose_run_ended_or_moved_to_an_agent_is_refused
    append("step.entered", { "from" => "approve", "to" => "build", "trigger" => "changes", "turn" => 1 })
    append("turn.started", { "role" => "dev", "turn" => 1 })
    assert_not_waiting
    append("run.ended", { "cause" => "blocked", "reason" => "halted" })
    assert_not_waiting
  end

  def test_a_turn_that_is_no_owner_turn_of_the_runners_is_refused
    append("turn.started", { "role" => "owner", "turn" => 1 }, author: "agent:r-1/dev")
    [last["id"], "r-1:4", "r-1:99", "r-2:5", "", 5].each { |turn| assert_not_waiting(turn: turn) }
    assert_ok act(turn: TURN)
  end

  def test_an_answer_for_the_open_visit_is_taken_after_a_resume
    append("run.paused", { "by" => "owner", "why" => "maintenance", "stop" => "s", "waiting" => "owner" })
    append("run.resumed", { "by" => "owner" })
    append("run.started", { "cause" => "resume" })
    assert_ok act(turn: TURN)
  end

  # A visit that is still open, in a run no runner holds just now, is not
  # "no longer waiting": the answer can be given once the run is back.
  def test_an_open_visit_in_a_paused_or_stale_run_is_refused_as_any_answer_is
    assert_refused(67, "run r-1 is not live (no runner holds its lock).") { act(turn: TURN, live: false) }
    append("run.paused", { "by" => "owner", "why" => "maintenance", "stop" => "s", "waiting" => "owner" })
    assert_refused(67, "no owner step is waiting for an answer in run r-1 (it is paused).") { act(turn: TURN) }
  end

  # -- the run moves on between the check and the append --

  # A store in which the block runs just before the first answer is appended.
  def racing_store(&meanwhile)
    Class.new(Wf::Store) do
      define_method(:append) do |run, **more|
        (race, meanwhile = meanwhile, nil).first&.call
        super(run, **more)
      end
    end.new(@store.root, clock: Wf::FakeClock.new)
  end

  def test_a_log_that_grew_meanwhile_is_checked_again
    grown = racing_store { append("agent.signaled", { "role" => "dev", "signal" => "idle" }) }
    assert_ok act(turn: TURN, store: grown)
    assert_equal [7, "approve"], [last["seq"], state.report["exit"]]
  end

  # The whole next visit fits in the gap: the same step, waiting again.
  def test_a_visit_that_ends_as_its_answer_is_recorded_is_not_answered_on_the_next
    racing = racing_store { act(via: VIA, live: false) && come_back }
    assert_not_waiting(store: racing, before: 9)
    assert_nil state.report
    assert_equal "turn.started", last["type"]
  end

  # Two answers to one visit at once: the log takes one.
  def test_two_answers_at_once_record_one
    results = @store.hold_run("r-1") do
      Array.new(8) do
        Thread.new { act(turn: TURN, live: false, store: Wf::Store.new(@store.root, clock: Wf::FakeClock.new)) }
      end.map(&:value)
    end
    assert_equal 1, results.grep(Wf::Actions::Answer::Ok).size
    assert_equal 6, events.size
  end
end
