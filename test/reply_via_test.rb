# frozen_string_literal: true

require "test_helper"

# Wf::Actions::Reply.call(via:): an answer given through a hook says which
# hook and which remote person gave it (cycle inbox-hooks 04). The owner key
# signs it as it signs any answer; without via the payload is today's.
class ReplyViaTest < Minitest::Test
  include WfTestHelpers

  OPTIONS = [{ "label" => "Spaces", "description" => nil }, { "label" => "Tabs", "description" => nil }].freeze
  VIA = { hook: "github", author: "octocat", url: "https://example.test/1" }.freeze

  def setup
    @tmp = File.realpath(Dir.mktmpdir("wf-reply-via"))
    @env = { "WF_STATE_DIR" => File.join(@tmp, ".wf"), "XDG_STATE_HOME" => File.join(@tmp, "state") }
    @key = Wf::OwnerKey.init!(Wf::OwnerKey.dir(@env))
    @store = Wf::Store.new(@env["WF_STATE_DIR"], clock: Wf::FakeClock.new)
  end

  def teardown = FileUtils.rm_rf(@tmp)

  def append(type, payload, author: "runner") = @store.append("r-1", type: type, author: author, payload: payload)

  def asked
    append("workflow.bound", { "workflow" => "fix", "digest" => "d" })
    append("run.started", { "cause" => "start" })
    append("principal.bound", { "role" => "owner", "key_id" => @key.key_id, "public_key" => @key.public_key })
    append("step.entered", { "from" => nil, "to" => "build", "trigger" => "start", "turn" => 0 })
    append("turn.started", { "role" => "dev", "turn" => 1 })
    append("question.asked", { "step" => "build", "turn" => 1, "text_ref" => @store.put_blob("Tabs or spaces?"),
                               "options" => OPTIONS }, author: "agent:r-1/dev")
  end

  def act(via:, text: "", pick: nil)
    @store.hold_run("r-1") do
      Wf::Actions::Reply.call(store: @store, run: "r-1", text: text, key: @key, pick: pick, via: via)
    end
  end

  def last = @store.events("r-1").last
  def state = Wf::Signatures.project(@store.events("r-1"))

  def assert_refused(result, *messages)
    assert_instance_of Wf::Actions::Reply::Rejected, result
    assert_equal 66, result.code
    messages.each { |m| assert_includes result.message, m }
    assert_includes result.message, "wf: nothing was recorded."
    assert_equal 6, @store.events("r-1").size
  end

  def test_via_is_recorded_signed_by_the_owner_key
    asked
    assert_instance_of Wf::Actions::Reply::Ok, act(via: VIA, pick: 2, text: "and fix it")
    assert_equal({ "question" => "r-1:6", "text_ref" => Digest::SHA256.hexdigest("and fix it"), "pick" => "Tabs",
                   "via" => { "hook" => "github", "author" => "octocat", "url" => "https://example.test/1" } },
                 last["payload"])
    assert_equal "owner", last["author"]
    assert_equal @key.key_id, last["key_id"]
    assert_includes Wf::Signatures.verified(@store.events("r-1")), last["seq"]
    assert_equal({ hook: "github", author: "octocat", url: "https://example.test/1" }, state.question[:via])
    assert_empty state.anomalies
  end

  def test_string_keys_and_no_url
    asked
    act(via: { "hook" => "fizzy", "author" => "someone" }, text: "Neither.")
    assert_equal({ "hook" => "fizzy", "author" => "someone", "url" => nil }, last["payload"]["via"])
    assert_includes Wf::Signatures.verified(@store.events("r-1")), last["seq"]
  end

  def test_without_via_the_payload_is_todays
    asked
    act(via: nil, text: "Neither.")
    assert_equal({ "question" => "r-1:6", "text_ref" => Digest::SHA256.hexdigest("Neither.") }, last["payload"])
    assert_nil state.question[:via]
  end

  def test_a_via_without_hook_or_author_is_refused
    asked
    assert_refused act(via: { author: "octocat" }, text: "x"), "wf: the answer's via needs a hook and an author."
    assert_refused act(via: { hook: "github", author: " " }, text: "x"), "wf: the answer's via needs a hook and an author."
    assert_refused act(via: "github", text: "x"), "wf: the answer's via needs a hook and an author."
  end

  def test_a_via_field_that_is_not_a_string_is_refused
    asked
    assert_refused act(via: VIA.merge(url: 3), text: "x"), "wf: the answer's via url is not a string."
  end

  def test_a_via_field_over_the_inline_cap_is_refused
    asked
    long = "a" * (Wf::Store::INLINE_CAP + 1)
    assert_refused act(via: VIA.merge(author: long), text: "x"),
                   "wf: the answer's via author is #{long.bytesize} bytes; the limit is #{Wf::Store::INLINE_CAP}."
  end

  # -- question: the one the answer is for (a hook's answer, given a while ago) --

  def answer_to(question, store: @store)
    @store.hold_run("r-1") do
      Wf::Actions::Reply.call(store: store, run: "r-1", text: "", key: @key, pick: 2, via: VIA, question: question)
    end
  end

  def ask_again
    append("question.delivered", { "question" => "r-1:6", "turn" => 1 })
    append("question.asked", { "step" => "build", "turn" => 1, "text_ref" => @store.put_blob("Two or four?"),
                               "options" => OPTIONS }, author: "agent:r-1/dev")
  end

  def test_an_answer_to_the_open_question_is_recorded
    asked
    assert_instance_of Wf::Actions::Reply::Ok, answer_to("r-1:6")
    assert_equal "r-1:6", last.dig("payload", "question")
  end

  def test_an_answer_to_an_earlier_question_is_refused
    asked
    act(via: VIA, pick: 1)
    ask_again
    result = answer_to("r-1:6")
    assert_instance_of Wf::Actions::Reply::Rejected, result
    assert_equal [67, "wf: question r-1:6 is no longer open in run r-1.\nwf: nothing was recorded."], [result.code, result.message]
    assert_equal [9, nil], [@store.events("r-1").size, state.question[:answer_seq]]
  end

  # The run moves on between the check and the append: the answer is checked
  # again, against the log it is appended to.
  def test_a_question_that_ends_as_its_answer_is_recorded_is_not_answered
    asked
    racing = racing_store { append("step.entered", { "from" => "build", "to" => "review", "trigger" => "done", "turn" => 1 }) }
    assert_instance_of Wf::Actions::Reply::Rejected, answer_to("r-1:6", store: racing)
    assert_equal "step.entered", last["type"]
  end

  def test_an_event_that_leaves_the_question_open_does_not_refuse_its_answer
    asked
    assert_instance_of Wf::Actions::Reply::Ok, answer_to("r-1:6", store: racing_store { append("note.added", {}) })
    assert_equal [8, "Tabs"], [last["seq"], state.question[:pick]]
  end

  # A store in which the block runs just before the first answer is appended.
  def racing_store(&meanwhile)
    Class.new(Wf::Store) do
      define_method(:append) do |run, **more|
        (race, meanwhile = meanwhile, nil).first&.call
        super(run, **more)
      end
    end.new(@store.root, clock: Wf::FakeClock.new)
  end
end
