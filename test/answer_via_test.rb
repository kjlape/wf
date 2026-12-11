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
end
