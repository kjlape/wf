# frozen_string_literal: true

require "test_helper"

# Inbox hooks 05: when a question ends, however it ends, its remote item is
# closed with a comment saying how (Hooks::Outcome, Hooks::Close, after
# poll). A stale or paused run's question has not ended (O4).
class HooksCloseTest < Minitest::Test
  FAKE = File.expand_path("fixtures/wf-hook-fake", __dir__)
  OPTIONS = [{ "label" => "Spaces", "description" => nil }, { "label" => "Tabs", "description" => nil }].freeze
  KEY = "r-1:6@alpha"
  URL = "https://example.invalid/fake/#{KEY}"
  LEFT = { "from" => "build", "to" => "review", "trigger" => "done", "turn" => 1, "script" => false }.freeze

  def setup
    @tmp = File.realpath(Dir.mktmpdir("wf-hooks-close"))
    @env = { "XDG_STATE_HOME" => File.join(@tmp, "state"), "XDG_CONFIG_HOME" => File.join(@tmp, "config"),
             "HOME" => @tmp, "PATH" => ENV.fetch("PATH"), "LC_ALL" => "C.UTF-8",
             "WF_HOOK_FAKE_LOG" => File.join(@tmp, "log.jsonl"), "WF_HOOK_FAKE_SCRIPT" => File.join(@tmp, "script.json") }
    @key = Wf::OwnerKey.init!(Wf::OwnerKey.dir(@env))
    @clock = Wf::FakeClock.new
    path = Wf::Config.path(@env)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, %([hooks.fake]\nadapter = "#{FAKE}"\nwhitelist = ["octocat"]\n))
    @root = File.join(@tmp, "roots", "alpha")
    FileUtils.mkdir_p(File.join(@root, "runs"))
    Wf::Projects.new(@env).note(Struct.new(:name, :state_root, :checkout).new("alpha", @root, @tmp))
  end

  def teardown = FileUtils.rm_rf(@tmp)

  def store = @store ||= Wf::Store.new(@root, clock: @clock)
  def script(verbs) = File.write(@env["WF_HOOK_FAKE_SCRIPT"], JSON.generate(verbs))
  def append(type, payload, author: "runner", run: "r-1") = store.append(run, type: type, author: author, payload: payload)

  # An agent's open question, at seq 6 of its run.
  def asked(options: OPTIONS, run: "r-1")
    append("workflow.bound", { "workflow" => "fix", "digest" => "d" }, run: run)
    append("run.started", { "cause" => "start" }, run: run)
    append("principal.bound", { "role" => "owner", "key_id" => @key.key_id, "public_key" => @key.public_key }, run: run)
    append("step.entered", { "from" => nil, "to" => "build", "trigger" => "start", "turn" => 0, "script" => false }, run: run)
    append("turn.started", { "role" => "dev", "turn" => 1 }, run: run)
    append("question.asked", { "step" => "build", "turn" => 1, "text_ref" => store.put_blob("Tabs or spaces?"),
                               "options" => options }, author: "agent:#{run}/dev", run: run)
  end

  def reply(text = "", **more)
    result = store.hold_run("r-1") { Wf::Actions::Reply.call(store: store, run: "r-1", text: text, key: @key, **more) }
    assert_instance_of Wf::Actions::Reply::Ok, result
  end

  # An option picked remotely, reported by the next polls.
  def picked_remotely(**more)
    at = "2026-12-10T10:0"
    script({ **more, "poll" => { "signals" => [
      { "key" => KEY, "kind" => "comment", "id" => "o2", "author" => "bot", "text" => "2. Tabs", "at" => "#{at}0:00Z", "option" => 2 },
      { "key" => KEY, "kind" => "thumbs_up", "comment_id" => "o2", "by" => "octocat", "at" => "#{at}3:00Z" }
    ] } })
  end

  def wf_poll(live: true)
    out = StringIO.new
    pass = -> { Wf::CLI.start(%w[hooks poll], env: @env, out: out, err: out, clock: @clock) }
    [live ? store.hold_run("r-1") { pass.call } : pass.call, out.string]
  end

  def requests(verb) = File.readlines(@env["WF_HOOK_FAKE_LOG"]).map { |l| JSON.parse(l) }.select { |r| r["verb"] == verb }
  def outcomes = requests("close").map { |r| r["outcome"].values_at("kind", "text") }
  def state = Wf::Hooks::State.read("fake", @env)
  def item = state.items[KEY]
  def dropped = state.ignored.map { |i| i.values_at("key", "author", "why") }

  def outcome(id = "r-1:6", hook: "fake")
    Wf::Hooks::Outcome.for(store.events("r-1"), id, hook: hook, blob: store.method(:blob))
  end

  # -- the outcome, from the log --

  def test_an_open_question_has_no_outcome
    asked
    assert_nil outcome
    assert_nil outcome("r-1:99")
    append("run.paused", { "by" => "owner" })
    assert_nil outcome
  end

  def test_an_answer_given_in_wf
    asked
    reply("and fix .editorconfig", pick: 1)
    assert_equal ["answered_local", "Answered in wf."], [outcome.kind, outcome.text]
  end

  # What was typed in wf stays on this machine.
  def test_an_answer_given_in_wf_keeps_its_text_out_of_the_comment
    asked
    reply("Neither.\nRun the formatter.")
    assert_equal "Answered in wf.", outcome.text
  end

  def test_an_answer_outside_the_options_shows_its_first_line
    asked
    reply("Neither.\nRun the formatter.", via: { hook: "fake", author: "octocat", url: URL })
    assert_equal "Answered via fake (octocat): Neither.…", outcome.text
  end

  def test_a_long_answer_is_cut
    asked
    reply("x" * 300, via: { hook: "fake", author: "octocat", url: URL })
    assert_equal "Answered via fake (octocat): #{"x" * 199}…", outcome.text
  end

  def test_an_answer_through_the_hook_names_who_gave_it
    asked
    reply(pick: 2, via: { hook: "fake", author: "octocat", url: URL })
    assert_equal ["answered_remote", "Answered via fake (octocat): picked Tabs."], [outcome.kind, outcome.text]
  end

  # Whoever answered on another service may be unknown on this one.
  def test_an_answer_through_another_hook_leaves_out_who_gave_it
    asked
    reply(pick: 2, via: { hook: "fake", author: "octocat", url: URL })
    other = outcome(hook: "other")
    assert_equal ["answered_remote", "Answered via fake: picked Tabs."], [other.kind, other.text]
  end

  def test_a_forged_answer_is_no_answer
    asked
    append("question.answered", { "question" => "r-1:6", "text_ref" => store.put_blob("x") }, author: "owner")
    assert_nil outcome
  end

  def test_a_step_that_ended
    asked
    append("step.entered", LEFT)
    append("run.ended", { "cause" => "done", "rc" => 0 })
    assert_equal ["step_ended", "Closed: step build ended before an answer."], [outcome.kind, outcome.text]
  end

  def test_a_run_that_ended
    asked
    append("run.ended", { "cause" => "blocked", "reason" => "halted", "rc" => 1 })
    assert_equal ["run_ended", "Closed: the run ended (blocked) before an answer."], [outcome.kind, outcome.text]
  end

  # A delivered answer lets the agent ask again in the same step.
  def test_an_earlier_question_of_the_step_keeps_its_outcome
    asked
    reply(pick: 1)
    append("question.delivered", { "question" => "r-1:6", "turn" => 1 })
    append("question.asked", { "step" => "build", "turn" => 1, "text_ref" => store.put_blob("Two?"), "options" => nil },
           author: "agent:r-1/dev")
    append("step.entered", LEFT)
    assert_equal "Answered in wf.", outcome.text
    assert_equal "step_ended", outcome("r-1:9").kind
  end

  # -- the close phase --

  def test_a_question_answered_in_wf_is_closed_on_the_next_pass_and_polled_no_more
    asked
    wf_poll
    reply(pick: 1)
    @clock.sleep(30)
    assert_equal [0, "fake  forwarded 0, closed 1\n"], wf_poll
    close, = requests("close")
    assert_equal({ "key" => KEY, "ref" => "fake:#{KEY}" }, close["item"])
    assert_equal({ "kind" => "answered_local", "text" => "Answered in wf." }, close["outcome"])
    assert_equal "2026-11-16T22:00:30Z", item["closed_at"]

    polls = requests("poll").size
    picked_remotely
    assert_equal [0, "fake  forwarded 0\n"], wf_poll
    assert_equal [polls, 1, []], [requests("poll").size, requests("close").size, state.ignored]
  end

  def test_a_remote_answer_closes_its_item_in_the_pass_that_records_it
    asked
    wf_poll
    picked_remotely
    wf_poll
    assert_equal [["answered_remote", "Answered via fake (octocat): picked Tabs."]], outcomes
  end

  def test_a_step_ending_closes_the_item
    asked
    wf_poll
    append("step.entered", LEFT)
    wf_poll
    assert_equal [["step_ended", "Closed: step build ended before an answer."]], outcomes
  end

  def test_a_run_ending_closes_the_item
    asked
    wf_poll
    append("run.ended", { "cause" => "error", "reason" => "interrupted", "rc" => 130 })
    wf_poll(live: false)
    assert_equal [["run_ended", "Closed: the run ended (error) before an answer."]], outcomes
  end

  def test_a_stale_or_paused_runs_question_stays_open_with_its_held_answer
    asked
    wf_poll
    picked_remotely
    wf_poll(live: false)
    append("run.paused", { "by" => "owner" })
    wf_poll(live: false)
    assert_empty outcomes
    assert_equal 2, item["pending"]["pick"]
    refute item.key?("closed_at")
  end

  def held
    asked
    wf_poll
    picked_remotely
    wf_poll(live: false)
    assert item["pending"]
  end

  def test_a_held_answer_whose_step_ended_is_dropped_and_noted
    held
    append("step.entered", LEFT)
    wf_poll
    assert_equal ["step_ended"], outcomes.map(&:first)
    refute item.key?("pending")
    assert_equal [[KEY, "octocat", "held answer dropped: the step ended"]], dropped
  end

  def test_a_held_answer_whose_run_ended_is_dropped_and_noted
    held
    append("run.ended", { "cause" => "done", "rc" => 0 })
    wf_poll(live: false)
    assert_equal [[KEY, "octocat", "held answer dropped: the run ended"]], dropped
  end

  def test_a_held_answer_to_a_question_answered_in_wf_is_dropped_and_noted
    held
    reply(pick: 1)
    wf_poll
    assert_equal [[KEY, "octocat", "held answer dropped: the question was answered in wf"]], dropped
  end

  def test_a_held_answer_to_a_question_answered_through_another_hook_is_dropped_and_noted
    held
    reply(pick: 1, via: { hook: "other", author: "octocat", url: nil })
    wf_poll
    assert_equal [[KEY, "octocat", "held answer dropped: the question was answered via other"]], dropped
  end

  # A pass cut short after recording the held answer left it in the state.
  def test_a_held_answer_that_was_recorded_is_not_noted_as_dropped
    held
    reply(pick: 2, via: { hook: "fake", author: "octocat", url: URL })
    wf_poll
    assert_empty dropped
    refute item.key?("pending")
  end

  def test_a_failing_close_is_the_hook_failing_and_is_retried
    held
    append("step.entered", LEFT)
    picked_remotely("close" => { "error" => "example/inbox#12: locked" })
    assert_equal [1, "fake  failing: example/inbox#12: locked\n"], wf_poll
    assert_equal [2, nil, []], [item["pending"]["pick"], item["closed_at"], state.ignored]
    assert_equal "example/inbox#12: locked", state.error

    picked_remotely
    assert_equal [0, "fake  forwarded 0, closed 1\n"], wf_poll
    assert_nil state.error
    assert_equal 1, dropped.size
  end

  def test_an_item_gone_by_its_close_is_noted_and_tried_no_more
    held
    append("step.entered", LEFT)
    picked_remotely("close" => { "gone" => true })
    assert_equal [0, "fake  forwarded 0\n"], wf_poll
    assert_equal [[KEY, "octocat", "held answer dropped: the step ended"], [KEY, nil, "remote item deleted; no longer tracked"]], dropped
    assert_equal [0, "fake  forwarded 0\n"], wf_poll
    assert_equal [1, 2, nil], [requests("close").size, dropped.size, state.error]
  end

  def test_an_item_gone_before_its_question_ended_is_not_closed_and_its_held_answer_is_dropped
    held
    script("poll" => { "signals" => [], "gone" => [KEY] })
    wf_poll(live: false)
    append("step.entered", LEFT)
    wf_poll
    assert_empty requests("close")
    refute item.key?("pending")
    assert_equal [nil, "octocat"], dropped.map { |d| d[1] }
  end

  # One item the service will not close does not keep the others open.
  def test_a_refused_close_does_not_hold_up_the_other_items
    asked
    asked(run: "r-2")
    store.hold_run("r-2") { wf_poll }
    %w[r-1 r-2].each { |run| append("run.ended", { "cause" => "done", "rc" => 0 }, run: run) }
    calls = []
    call = lambda do |_hook, verb, body, **|
      next { "signals" => [] } unless verb == "close"

      calls << body[:item][:key]
      calls.size == 1 ? raise(Wf::Hooks::Refused, "no") : {}
    end
    hook = Wf::Hooks::Hook.new(name: "fake", adapter: FAKE, whitelist: %w[octocat], settings: {})
    error = assert_raises(Wf::Hooks::Failed) { Wf::Hooks::Pass.new(hook, env: @env, clock: @clock, key: @key, call: call).run }
    assert_equal ["no", ["r-2:6@alpha", KEY]], [error.message, calls]
    assert_equal [false, true], state.items.values.map { |i| i.key?("closed_at") }
  end

  def test_an_item_whose_runs_log_cannot_be_read_is_left_for_the_next_pass
    asked
    wf_poll
    reply(pick: 1)
    path = store.events_path("r-1")
    log = File.read(path)
    File.write(path, "junk\n#{log}")
    Wf::Hooks::Close.new(Wf::Hooks::Hook.new(name: "fake"), state: state, call: ->(*) { flunk "closed" }, clock: @clock, now: "now",
                                                                        failed: method(:raise)).run
    File.write(path, log)
    wf_poll
    assert_equal ["answered_local"], outcomes.map(&:first)
  end

  # -- a pass killed under way (the daemon's stop) keeps what it did --

  # A pass in a thread of its own, killed when its nth call of verb is under
  # way; the other calls answer as results says.
  def killed_at(verb, nth: 1, results: {})
    under_way = Queue.new
    calls = Hash.new(0)
    call = lambda do |_hook, v, body, **|
      if v == verb && (calls[v] += 1) == nth
        under_way << true
        sleep
      end
      results.fetch(v, { "signals" => [], "ref" => "x", "url" => "u" })
    end
    hook = Wf::Hooks::Hook.new(name: "fake", adapter: FAKE, whitelist: %w[octocat], settings: {})
    pass = Wf::Hooks::Pass.new(hook, env: @env, clock: @clock, key: @key, call: call)
    thread = Thread.new { store.hold_run("r-1") { store.hold_run("r-2") { pass.run } } }
    under_way.pop
    thread.kill.join
  end

  def test_a_pass_killed_under_way_keeps_the_items_it_forwarded
    asked
    asked(run: "r-2")
    killed_at("forward", nth: 2)
    assert_equal 1, state.items.size
  end

  def test_a_pass_killed_under_way_keeps_that_a_held_answer_was_recorded
    asked
    asked(run: "r-2")
    Wf::Hooks::State.with("fake", @env) do |s|
      s.forwarded!(KEY, root: @root, ref: "x", url: "u", at: "t")
      s.items[KEY]["pending"] = { "text" => "", "pick" => 2, "via" => { "hook" => "fake", "author" => "octocat", "url" => "u" },
                                  "at" => "2026-12-10T10:03:00Z" }
    end
    picked_remotely
    signals = JSON.parse(File.read(@env["WF_HOOK_FAKE_SCRIPT"]))["poll"]
    killed_at("close", results: { "poll" => signals })
    assert_equal 1, store.events("r-1").count { |e| e["type"] == "question.answered" }
    refute item.key?("pending")
  end

  def test_a_pass_killed_under_way_keeps_the_items_it_closed
    asked
    asked(run: "r-2")
    store.hold_run("r-2") { wf_poll }
    %w[r-1 r-2].each { |run| append("run.ended", { "cause" => "done", "rc" => 0 }, run: run) }
    killed_at("close", nth: 2)
    assert_equal [true, false], state.items.values.map { |i| i.key?("closed_at") }
  end

  def test_a_pass_killed_under_way_keeps_the_items_it_found_gone
    asked
    asked(run: "r-2")
    store.hold_run("r-2") { wf_poll }
    %w[r-1 r-2].each { |run| append("run.ended", { "cause" => "done", "rc" => 0 }, run: run) }
    killed_at("close", nth: 2, results: { "close" => { "gone" => true } })
    assert_equal [true, false], state.items.values.map { |i| i.key?("gone_at") }
  end
end
