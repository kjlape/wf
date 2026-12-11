# frozen_string_literal: true

require "test_helper"

# One bad item does not wedge a hook: a pass records a failed call, or a log
# it can't read, and carries on with its other items and phases; the hook is
# failing with the first reason once the pass is done.
class HooksFailingItemTest < Minitest::Test
  OPTIONS = [{ "label" => "Spaces", "description" => nil }, { "label" => "Tabs", "description" => nil }].freeze
  FAILED = Wf::Hooks::Failed
  TIMED_OUT = Wf::Hooks::TimedOut

  def setup
    @tmp = File.realpath(Dir.mktmpdir("wf-hooks-failing"))
    @env = { "XDG_STATE_HOME" => File.join(@tmp, "state"), "HOME" => @tmp, "PATH" => ENV.fetch("PATH") }
    @key = Wf::OwnerKey.init!(Wf::OwnerKey.dir(@env))
    @clock = Wf::FakeClock.new
    @stores = {}
    @calls = []
    @answers = {}
  end

  def teardown = FileUtils.rm_rf(@tmp)

  def store(name = "alpha")
    @stores[name] ||= begin
      root = File.join(@tmp, "roots", name)
      FileUtils.mkdir_p(File.join(root, "runs"))
      Wf::Projects.new(@env).note(Struct.new(:name, :state_root, :checkout).new(name, root, @tmp))
      Wf::Store.new(root, clock: @clock)
    end
  end

  # An agent's open question, at seq 6 of its run.
  def asked(run, name: "alpha", text: "Tabs or spaces?")
    st = store(name)
    add = ->(type, payload, author = "runner") { st.append(run, type: type, author: author, payload: payload) }
    add.("workflow.bound", { "workflow" => "fix", "digest" => "d" })
    add.("run.started", { "cause" => "start" })
    add.("principal.bound", { "role" => "owner", "key_id" => @key.key_id, "public_key" => @key.public_key })
    add.("step.entered", { "from" => nil, "to" => "build", "trigger" => "start", "turn" => 0, "script" => false })
    add.("turn.started", { "role" => "dev", "turn" => 1 })
    add.("question.asked", { "step" => "build", "turn" => 1, "text_ref" => st.put_blob(text), "options" => OPTIONS }, "agent:#{run}/dev")
  end

  def ended(run) = store.append(run, type: "run.ended", author: "runner", payload: { "cause" => "done", "rc" => 0 })

  # What the adapter answers: verb => a result, an error to raise, or either
  # by the key of the question or item.
  def answer(**verbs) = @answers.merge!(verbs.transform_keys(&:to_s))

  def adapter(verb, body)
    key = body.dig(:question, :key) || body.dig(:item, :key)
    @calls << [verb, key].compact
    reply = @answers[verb]
    reply = reply[key] if reply.is_a?(Hash) && reply.key?(key)
    raise reply if reply.is_a?(Exception)

    reply || { "ref" => "x", "url" => "u", "signals" => [] }
  end

  # One pass with the runs live; the error it raised, or nil.
  def pass(*live)
    @calls.clear
    pass_in(live)
  end

  def pass_in(live)
    return live.first.then { |name, run| store(name).hold_run(run) { pass_in(live.drop(1)) } } if live.any?

    hook = Wf::Hooks::Hook.new(name: "fake", adapter: "fake", whitelist: %w[octocat], settings: {})
    @pass = Wf::Hooks::Pass.new(hook, env: @env, clock: @clock, key: @key, call: ->(_, verb, body, **) { adapter(verb, body) })
    @pass.run
    nil
  rescue Wf::Hooks::Failed => e
    e.message
  end

  def state = Wf::Hooks::State.read("fake", @env)
  def answered(run, name: "alpha") = store(name).events(run).count { |e| e["type"] == "question.answered" }
  def key(run, name: "alpha") = "#{run}:6@#{name}"

  def picked(run, at: "03")
    [{ "key" => key(run), "kind" => "comment", "id" => "o2", "author" => "bot", "text" => "2. Tabs", "at" => "2026-12-10T10:00:00Z",
       "option" => 2 },
     { "key" => key(run), "kind" => "thumbs_up", "comment_id" => "o2", "by" => "octocat", "at" => "2026-12-10T10:#{at}:00Z" }]
  end

  R1 = %w[alpha r-1].freeze
  R2 = %w[alpha r-2].freeze
  R3 = %w[alpha r-3].freeze

  # -- forward --

  def test_a_failed_forward_does_not_hold_up_the_other_questions_the_poll_and_the_closes
    asked("r-1")
    asked("r-3")
    pass(R1, R3)
    ended("r-3")
    asked("r-2")
    asked("r-4")
    answer(forward: { key("r-2") => FAILED.new("exit 1: boom") }, poll: { "signals" => picked("r-1") })
    assert_equal "exit 1: boom", pass(R1, R2, %w[alpha r-4])
    assert_equal [1, 1, 2], [answered("r-1"), @pass.counts["forwarded"], @pass.counts["closed"]]
    assert_equal [key("r-3"), key("r-1"), key("r-4")].sort, state.items.keys.sort
    assert_equal ["exit 1: boom", "2026-11-16T22:00:00Z"], [state.error, state.failing_since]

    answer(forward: nil)
    assert_nil pass(R2)
    assert_nil state.error
  end

  def test_the_first_reason_is_the_hooks
    asked("r-1")
    pass(R1)
    asked("r-2")
    answer(forward: FAILED.new("first"), poll: FAILED.new("second"))
    assert_equal "first", pass(R1, R2)
  end

  def test_after_a_forward_times_out_no_other_is_tried_in_the_pass_but_the_poll_is
    asked("r-1")
    pass(R1)
    asked("r-2")
    asked("r-3")
    answer(forward: TIMED_OUT.new("no result in 60s"))
    assert_equal "no result in 60s", pass(R1, R2, R3)
    assert_equal %w[forward poll], @calls.map(&:first)
  end

  # -- poll and close --

  def test_a_failed_poll_does_not_stop_the_closes
    asked("r-1")
    pass(R1)
    ended("r-1")
    [FAILED.new("exit 1"), Wf::Hooks::Refused.new("gh: no"), TIMED_OUT.new("no result in 60s")].each_with_index do |error, i|
      Wf::Hooks::State.with("fake", @env) { |s| s.items[key("r-1")].delete("closed_at") } if i.positive?
      answer(poll: error)
      assert_equal error.message, pass
      assert state.items[key("r-1")]["closed_at"], error.class.name
    end
  end

  def test_a_failed_close_does_not_hold_up_the_others
    %w[r-1 r-2].each { |r| asked(r) }
    pass(R1, R2)
    %w[r-1 r-2].each { |r| ended(r) }
    answer(close: { key("r-2") => FAILED.new("exit 1") })
    assert_equal "exit 1", pass
    assert_equal [key("r-1")], state.items.select { |_, i| i["closed_at"] }.keys
  end

  def test_after_a_close_times_out_no_other_is_tried_in_the_pass
    %w[r-1 r-2].each { |r| asked(r) }
    pass(R1, R2)
    %w[r-1 r-2].each { |r| ended(r) }
    answer(close: TIMED_OUT.new("no result in 60s"))
    assert_equal "no result in 60s", pass
    assert_equal %w[poll close], @calls.map(&:first)
  end

  # -- a poll that could not read every item (errors) --

  def test_an_item_the_poll_could_not_read_makes_the_hook_failing_and_the_others_count
    %w[r-1 r-2].each { |r| asked(r) }
    pass(R1, R2)
    answer(poll: { "signals" => [*picked("r-1"), *picked("r-2")], "errors" => { key("r-2") => "example/inbox#2: HTTP 502\nmore" } })
    assert_equal "example/inbox#2: HTTP 502", pass(R1, R2)
    assert_equal [1, 0], [answered("r-1"), answered("r-2")]
    assert_equal "example/inbox#2: HTTP 502", state.error

    answer(poll: { "signals" => picked("r-2"), "errors" => {} })
    assert_nil pass(R1, R2)
    assert_equal 1, answered("r-2")
  end

  # What wf can't tell the unread items by is a failed poll.
  def test_a_result_without_signals_or_with_malformed_errors_is_a_failed_poll
    asked("r-1")
    pass(R1)
    { {} => "poll: no signals", { "signals" => picked("r-1"), "errors" => ["x"] } => "poll: errors is not an object" }.each do |result, why|
      answer(poll: result)
      assert_equal why, pass(R1)
      assert_equal 0, answered("r-1")
    end
  end

  def test_a_malformed_signal_costs_only_its_own_item
    %w[r-1 r-2].each { |r| asked(r) }
    pass(R1, R2)
    bad = { "key" => key("r-2"), "kind" => "thumbs_up", "comment_id" => "o2", "by" => "octocat", "at" => "yesterday" }
    answer(poll: { "signals" => [bad, *picked("r-2"), *picked("r-1")] })
    assert_match(/\Apoll: not a signal: /, pass(R1, R2))
    assert_equal [1, 0], [answered("r-1"), answered("r-2")]
  end

  # -- a run's log wf can't read --

  def test_a_corrupt_log_costs_only_its_own_run
    { "junk\n" => /cannot read run r-1: .*corrupt event line\z/, "5\n" => /\Acannot read run r-1: /,
      "\"\xFF\"\n" => /\Acannot read run r-1: / }.each_with_index do |(line, why), i|
      asked("r-1", name: "p#{i}")
      asked("r-2", name: "p#{i}")
      log = store("p#{i}").events_path("r-1")
      File.binwrite(log, line.b + File.binread(log))
      assert_nil pass(["p#{i}", "r-1"], ["p#{i}", "r-2"]), line.inspect
      assert_equal [key("r-2", name: "p#{i}")], state.items.keys.last(1)
      assert_equal ["r-1@p#{i}"], state.not_forwarded.keys
      assert_match why, @pass.not_forwarded.first
    end
  end

  # A run that isn't live has no question to forward: its log isn't read.
  def test_a_corrupt_log_of_a_run_that_is_not_live_is_not_noted
    asked("r-1")
    asked("r-2")
    File.write(store.events_path("r-1"), "junk\n")
    assert_nil pass(R2)
    assert_equal [[key("r-2")], {}], [state.items.keys, state.not_forwarded]
  end

  def test_a_tracked_item_whose_log_is_corrupt_does_not_hold_up_the_others
    %w[r-1 r-2].each { |r| asked(r) }
    pass(R1, R2)
    ended("r-2")
    log = store.events_path("r-1")
    File.binwrite(log, "5\n#{File.binread(log)}")
    answer(poll: { "signals" => picked("r-1") })
    assert_nil pass
    assert_equal [key("r-2")], state.items.select { |_, i| i["closed_at"] }.keys
  end

  def test_a_question_that_is_not_utf_8_is_forwarded
    sent = nil
    asked("r-1", text: "caf\xE9?")
    hook = Wf::Hooks::Hook.new(name: "fake", adapter: "fake", whitelist: %w[octocat], settings: {})
    call = lambda do |_, verb, body, **|
      sent ||= JSON.generate(body) if verb == "forward"
      { "ref" => "x", "url" => "u", "signals" => [] }
    end
    store.hold_run("r-1") { Wf::Hooks::Pass.new(hook, env: @env, clock: @clock, key: @key, call: call).run }
    assert_equal "caf�?", JSON.parse(sent).dig("question", "text")
  end
end
