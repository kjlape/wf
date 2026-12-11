# frozen_string_literal: true

require "test_helper"

# Trust and step hooks 01: what a hook sends is a kind (Hooks::Kinds::Kind),
# and a pass takes every kind in its list through the same phases. A toy kind,
# with no run behind it, stands in for the ones to come.
class HooksKindsTest < Minitest::Test
  # What the toys of one test say and were told.
  World = Struct.new(:toys, :open, :ended, :record, :updates, :boom, :told, keyword_init: true)

  class Toy < Wf::Hooks::Kinds::Kind
    class << self
      attr_accessor :world
    end

    def name = "toy"
    def sends = "toys"
    def protocol = 2

    def outgoing
      boom(:outgoing)
      world.toys.map { |key| Wf::Hooks::Kinds::Outgoing.new(root: "/toys", key: key, body: { item: { kind: name, key: key } }) }
    end

    def sent?(outgoing, items) = items.key?(outgoing.key)
    def instead(outgoing, result) = result["too_long"] ? outgoing.with(body: { item: { key: outgoing.key, short: true } }) : nil
    def forwarded(outgoing, item, _result) = item["short"] = outgoing.body.dig(:item, :short)
    def follow(items) = world.told << [:follow, items.keys]
    def poll_fields(_key, _item) = { react: true }
    def open(_key, _item) = Wf::Hooks::Kinds::Target.new(open: world.open, options: 1)
    def decide(signals, target, held:) = Wf::Hooks::Answers.decide(signals, whitelist: @hook.whitelist, options: target.options, held: held)

    def record(key, _item, said, reading)
      boom(:record)
      world.told << [:record, key, said["pick"], reading.posts, reading.signals.map { |s| s["kind"] }]
      world.record
    end

    def late(_key, _target, _answer) = "too late to play"

    def ended(_key, _item)
      boom(:ended)
      world.ended && Wf::Hooks::Outcome::Ended.new(kind: "played", text: "Played.", dropped: "dropped", via: nil)
    end

    def update(key, _item)
      boom(:update)
      world.updates.map { |id| ["add", { item: { key: key }, add: { id: id } }, ->(result) { world.told << [:updated, id, result] }] }
    end

    private

    def world = self.class.world
    def boom(at) = world.boom == at && raise("toy broke")
  end

  KEY = "toy-1@alpha"
  QUESTION = "r-1:6@alpha"
  PICKED = [{ "key" => KEY, "kind" => "comment", "id" => "o1", "author" => "bot", "text" => "1. Yes",
              "at" => "2026-12-10T10:00:00Z", "option" => 1 },
            { "key" => KEY, "kind" => "thumbs_up", "comment_id" => "o1", "by" => "octocat", "at" => "2026-12-10T10:03:00Z" }].freeze

  def setup
    @tmp = File.realpath(Dir.mktmpdir("wf-hooks-kinds"))
    @env = { "XDG_STATE_HOME" => File.join(@tmp, "state"), "HOME" => @tmp, "PATH" => ENV.fetch("PATH") }
    @key = Wf::OwnerKey.init!(Wf::OwnerKey.dir(@env))
    @clock = Wf::FakeClock.new
    @calls = []
    @answers = {}
    Toy.world = @world = World.new(toys: [KEY], open: true, ended: false, record: :recorded, updates: [], told: [])
  end

  def teardown = FileUtils.rm_rf(@tmp)

  def store
    @store ||= begin
      root = File.join(@tmp, "roots", "alpha")
      FileUtils.mkdir_p(File.join(root, "runs"))
      Wf::Projects.new(@env).note(Struct.new(:name, :state_root, :checkout).new("alpha", root, @tmp))
      Wf::Store.new(root, clock: @clock)
    end
  end

  # An agent's open question, at seq 6 of its run.
  def asked
    add = ->(type, payload, author = "runner") { store.append("r-1", type: type, author: author, payload: payload) }
    add.("workflow.bound", { "workflow" => "fix", "digest" => "d" })
    add.("run.started", { "cause" => "start" })
    add.("principal.bound", { "role" => "owner", "key_id" => @key.key_id, "public_key" => @key.public_key })
    add.("step.entered", { "from" => nil, "to" => "build", "trigger" => "start", "turn" => 0, "script" => false })
    add.("turn.started", { "role" => "dev", "turn" => 1 })
    add.("question.asked", { "step" => "build", "turn" => 1, "text_ref" => store.put_blob("Tabs?"), "options" => [] }, "agent:r-1/dev")
  end

  # A hook whose config says what it sends.
  def hook(sends)
    Wf::Hooks::Hook.new(name: "fake", adapter: "fake", whitelist: %w[octocat], settings: {}, sends: sends)
  end

  # One pass, run r-1 live; the error it raised, or nil. @calls: each call's
  # verb, protocol (nil: not said) and body.
  def pass(sends: %w[questions toys], kinds: [*Wf::Hooks::Kinds::ALL, Toy])
    @calls.clear
    @world.told.clear
    call = lambda do |_hook, verb, body, protocol: nil, **|
      @calls << [verb, protocol, body]
      reply = @answers[verb] || { "ref" => "ref", "url" => "u", "signals" => [] }
      reply = reply.call(body) if reply.is_a?(Proc)
      raise reply if reply.is_a?(Exception)

      reply
    end
    @pass = Wf::Hooks::Pass.new(hook(sends), env: @env, clock: @clock, key: @key, call: call, kinds: kinds)
    store.hold_run("r-1") { @pass.run }
    nil
  rescue StandardError => e
    e.message
  end

  def state = Wf::Hooks::State.read("fake", @env)
  def item = state.items[KEY]
  def calls(verb) = @calls.select { |v, *| v == verb }
  def verbs = @calls.map(&:first)
  def put(items) = Wf::Hooks::State.with("fake", @env) { |s| s.items.merge!(items) }

  def test_a_kind_added_to_the_list_is_forwarded_polled_recorded_and_closed
    assert_nil pass
    assert_equal ["forward", 2, { item: { kind: "toy", key: KEY } }], @calls.first
    assert_equal ["toy", "/toys", "ref", "u"], item.values_at("kind", "root", "ref", "url")

    @answers["poll"] = { "signals" => PICKED, "posts" => { KEY => { "react" => "f1" } } }
    @world.updates = %w[w-2]
    assert_nil pass
    assert_equal %w[add poll], verbs
    assert_equal ["poll", 2, { items: [{ key: KEY, ref: "ref", kind: "toy", react: true }] }], @calls.last
    assert_equal [[:follow, [KEY]], [:updated, "w-2", { "ref" => "ref", "url" => "u", "signals" => [] }],
                  [:record, KEY, 1, { "react" => "f1" }, %w[comment thumbs_up]]], @world.told
    assert_equal 1, @pass.counts["answered"]

    @world.updates = []
    @world.ended = true
    assert_nil pass
    assert_equal ["close", 2, { item: { key: KEY, ref: "ref" }, outcome: { kind: "played", text: "Played." } }], @calls.last
    assert_equal 1, @pass.counts["closed"]
    assert item["closed_at"]

    assert_nil pass
    assert_empty verbs
  end

  def test_an_answer_too_late_and_a_refused_one_are_noted_in_the_kinds_words
    pass
    @answers["poll"] = { "signals" => PICKED }
    @world.open = false
    pass
    assert_equal [[KEY, "octocat", "too late to play"]], state.ignored.map { |i| i.values_at("key", "author", "why") }

    @world.open = true
    @world.record = "no more toys"
    @answers["poll"] = { "signals" => [PICKED.first, PICKED.last.merge("by" => "OctoCat2"), PICKED.last.merge("by" => "octocat")] }
    Wf::Hooks::State.with("fake", @env) { |s| s.items[KEY].delete("noted") }
    pass
    assert_equal "no more toys", state.ignored.last["why"]
  end

  # What the adapter needs to hear for a kind whose item can be too long, and
  # what that kind keeps of the answer.
  def test_an_item_the_adapter_finds_too_long_goes_out_at_once_as_the_kind_says
    @answers["forward"] = ->(body) { body.dig(:item, :short) ? { "ref" => "ref", "url" => "u" } : { "too_long" => true } }
    assert_nil pass
    assert_equal %w[forward forward poll], verbs
    assert_equal ["ref", true, 1], [item["ref"], item["short"], @pass.counts["forwarded"]]
  end

  def test_an_item_too_long_even_as_the_kind_says_is_not_forwarded
    @answers["forward"] = { "too_long" => true }
    assert_nil pass
    assert_equal [%w[forward forward], {}], [verbs, state.items]
    assert_equal({ KEY => "too long to show" }, state.not_forwarded)
  end

  # A forward that failed part way, whose adapter says what it left: that is
  # tried again and no answer taken there, and it's closed if it ends first.
  def test_an_item_made_only_in_part_is_tried_again_and_closed_if_it_ends_first
    half = { "forward" => Wf::Hooks::Failed.new("HTTP 502", ref: "ref", url: "u"), "poll" => { "signals" => PICKED } }
    @answers = half.dup
    @world.updates = %w[w-2]
    2.times do
      assert_equal "HTTP 502", pass
      assert_equal %w[forward], verbs
      assert_equal ["toy", "/toys", "ref", "u", true], item.values_at("kind", "root", "ref", "url", "unfinished")
      assert_equal 0, @pass.counts["forwarded"]
    end

    @answers["forward"] = Wf::Hooks::Refused.new("no repo") # no ref this time: the item stays
    assert_nil pass
    assert_equal [true, { KEY => "no repo" }], [item["unfinished"], state.not_forwarded]

    @answers.delete("forward")
    @world.updates = []
    assert_nil pass
    assert_equal [%w[forward poll], nil, 1], [verbs, item["unfinished"], @pass.counts["answered"]]

    Wf::Hooks::State.with("fake", @env) { |s| s.items.clear }
    @answers = half.dup
    pass
    @world.toys = []
    @world.ended = true
    assert_nil pass
    assert_equal [%w[close], { key: KEY, ref: "ref" }], [verbs, @calls.last.last[:item]]
    assert item["closed_at"]
    assert_nil pass
    assert_empty verbs
  end

  def test_an_item_the_adapter_made_in_part_and_refused_is_kept
    @answers["forward"] = Wf::Hooks::Refused.new("already there", ref: "ref", url: "u")
    assert_nil pass
    assert_equal [true, { KEY => "already there" }], [item["unfinished"], state.not_forwarded]
  end

  def test_an_item_whose_update_finds_it_gone_is_tracked_no_more
    pass
    @world.updates = %w[w-2 w-3]
    @answers["add"] = { "gone" => true }
    assert_nil pass
    assert_equal %w[add], verbs
    assert item["gone_at"]
  end

  def test_a_failed_update_is_the_hook_failing_and_a_timeout_stops_its_verb
    @world.toys = [KEY, "toy-2@alpha"]
    pass
    @world.updates = %w[w-2]
    @answers["add"] = Wf::Hooks::Failed.new("exit 1")
    assert_equal "exit 1", pass
    assert_equal %w[add add poll], verbs
    @answers["add"] = Wf::Hooks::TimedOut.new("no result in 60s")
    assert_equal "no result in 60s", pass
    assert_equal %w[add poll], verbs
  end

  def test_a_thumbs_down_and_the_react_comment_reach_the_kind
    pass
    react = { "key" => KEY, "kind" => "comment", "id" => "r", "author" => "bot", "text" => "React here",
              "at" => "2026-12-10T10:00:00Z", "react" => true }
    down = { "key" => KEY, "kind" => "thumbs_down", "comment_id" => "r", "by" => "octocat", "at" => "2026-12-10T10:04:00Z" }
    @answers["poll"] = { "signals" => [*PICKED, react, down] }
    assert_nil pass
    assert_equal %w[comment thumbs_up comment thumbs_down], @world.told.last.last

    @answers["poll"] = { "signals" => [*PICKED, down.except("by", "at").merge("by" => "octocat")] }
    assert_match(/\Apoll: not a signal: /, pass)
  end

  def test_a_hook_that_no_longer_sends_a_kind_still_polls_and_closes_its_items
    pass
    @world.toys << "toy-2@alpha"
    @world.ended = true
    assert_nil pass(sends: %w[questions])
    assert_equal %w[poll close], verbs
  end

  def test_a_hook_that_says_nothing_sends_questions
    asked
    assert_nil pass(sends: nil)
    assert_equal [QUESTION], state.items.keys
  end

  def test_an_item_without_a_kind_is_a_question
    asked
    put(QUESTION => { "root" => store.root, "ref" => "x", "url" => "u", "forwarded_at" => "t" })
    @world.toys = []
    @answers["poll"] = { "signals" => [{ "key" => QUESTION, "kind" => "comment", "id" => "c1", "author" => "octocat",
                                         "text" => "Tabs", "at" => "2026-12-10T10:00:00Z" }] }
    assert_nil pass
    assert_equal [["poll", nil, { items: [{ key: QUESTION, ref: "x" }] }]], calls("poll")
    assert_equal ["Answered via fake (octocat): Tabs"], calls("close").map { |*, body| body[:outcome][:text] }
    assert_equal 1, store.events("r-1").count { |e| e["type"] == "question.answered" }
  end

  # A poll for each protocol, so an adapter that refuses one still reads the
  # items of the other.
  def test_an_item_is_polled_and_closed_at_its_own_protocol
    asked
    pass
    store.append("r-1", type: "run.ended", author: "runner", payload: { "cause" => "done", "rc" => 0 })
    @world.ended = true
    assert_nil pass
    assert_equal [[nil, [{ key: QUESTION, ref: "ref" }]], [2, [{ key: KEY, ref: "ref", kind: "toy", react: true }]]],
                 calls("poll").map { |_, protocol, body| [protocol, body[:items]] }
    assert_equal({ QUESTION => nil, KEY => 2 }, calls("close").to_h { |_, protocol, body| [body[:item][:key], protocol] })
  end

  def test_a_poll_refused_at_one_protocol_leaves_the_others_and_a_timeout_stops_them
    asked
    pass
    newer = ->(body) { body[:items].any? { |i| i[:kind] } }
    said = { "signals" => [{ "key" => QUESTION, "kind" => "comment", "id" => "c1", "author" => "octocat", "text" => "Tabs",
                             "at" => "2026-12-10T10:00:00Z" }] }
    @answers["poll"] = ->(body) { newer.(body) ? Wf::Hooks::Refused.new("unknown protocol 2") : said }
    assert_equal "unknown protocol 2", pass
    assert_equal [1, 1], [@pass.counts["answered"], @pass.counts["closed"]]

    put(QUESTION => { "root" => store.root, "ref" => "x", "url" => "u", "forwarded_at" => "t" })
    @answers["poll"] = Wf::Hooks::TimedOut.new("no result in 60s")
    assert_equal "no result in 60s", pass
    assert_equal 1, calls("poll").size
  end

  # An older wf reading a newer one's state file.
  def test_an_item_of_a_kind_not_in_the_list_is_left_alone
    pass
    @world.ended = true
    @answers["poll"] = { "signals" => PICKED, "gone" => [KEY] }
    before = item
    assert_nil pass(kinds: Wf::Hooks::Kinds::ALL)
    assert_empty verbs
    assert_equal before, item

    # Nor is one it finds gone with an answer held on it.
    held = { "text" => "", "via" => { "hook" => "fake", "author" => "mallory" } }
    put(KEY => before.merge("gone_at" => "t", "pending" => held))
    assert_nil pass(kinds: Wf::Hooks::Kinds::ALL)
    assert_equal held, item["pending"]
  end

  def test_one_kinds_failure_leaves_the_others_their_turn
    asked
    %i[outgoing update ended].each do |at|
      @world.boom = at
      assert_equal "toy broke", pass(kinds: [Toy, *Wf::Hooks::Kinds::ALL]), at.inspect
      assert_equal [true, "toy broke"], [state.items.key?(QUESTION), state.error]
      assert_equal "poll", verbs.last, at.inspect
    end

    @answers["poll"] = { "signals" => [*PICKED, { "key" => QUESTION, "kind" => "comment", "id" => "c1", "author" => "octocat",
                                                  "text" => "Tabs", "at" => "2026-12-10T10:00:00Z" }] }
    @world.boom = :record
    assert_equal "toy broke", pass(kinds: [Toy, *Wf::Hooks::Kinds::ALL])
    assert_equal 1, store.events("r-1").count { |e| e["type"] == "question.answered" }
    assert state.items[QUESTION]["closed_at"]
  end

  def test_held_when_record_says_hold_and_recorded_on_a_later_pass
    pass
    @answers["poll"] = { "signals" => PICKED }
    @world.record = :hold
    2.times { |i| assert_equal [nil, 1 - i], [pass, @pass.counts["held"]] }
    assert_equal 1, item.dig("pending", "pick")

    # A record that can't tell now changes nothing.
    @world.record = nil
    assert_nil pass
    assert_equal 1, item.dig("pending", "pick")

    @world.record = :recorded
    assert_nil pass
    assert_equal [1, false], [@pass.counts["answered"], item.key?("pending")]
  end

  # -- the list itself --

  def test_a_pass_takes_the_list_unless_told
    asked
    Wf::Hooks::Pass.new(hook(%w[questions]), env: @env, clock: @clock, key: @key, call: ->(*, **) { { "ref" => "x", "url" => "u", "signals" => [] } })
      .then { |plain| store.hold_run("r-1") { plain.run } }
    assert_equal [QUESTION], state.items.keys
  end

  def test_the_phases_name_no_kind
    %w[pass poll close].each { |f| refute_match(/question/i, File.read(File.join(Wf::ROOT, "lib/wf/hooks/#{f}.rb"), encoding: "UTF-8"), f) }
  end
end
