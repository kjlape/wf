# frozen_string_literal: true

require "test_helper"
require "support/acceptance"

# Inbox hooks 03: a pass polls every open item of the hook (Hooks::Poll,
# after forward), and the owner's answer given there is recorded as a signed
# question.answered with via, as if the owner had typed wf reply. An answer
# to a run that isn't live is held in the hook's state until it is (O4).
class HooksPollTest < Minitest::Test
  include WfTestHelpers
  include PlayScript

  FAKE = File.expand_path("fixtures/wf-hook-fake", __dir__)
  OPTIONS = [{ "label" => "Spaces", "description" => "matches the rest of the repo" },
             { "label" => "Tabs", "description" => nil }].freeze
  KEY = "r-1:6@alpha"
  URL = "https://example.invalid/fake/r-1:6@alpha"

  def setup
    @tmp = File.realpath(Dir.mktmpdir("wf-hooks-poll"))
    @env = { "XDG_STATE_HOME" => File.join(@tmp, "state"), "XDG_CONFIG_HOME" => File.join(@tmp, "config"),
             "HOME" => @tmp, "PATH" => ENV.fetch("PATH"), "LC_ALL" => "C.UTF-8",
             "WF_HOOK_FAKE_LOG" => File.join(@tmp, "log.jsonl"), "WF_HOOK_FAKE_SCRIPT" => File.join(@tmp, "script.json") }
    @key = Wf::OwnerKey.init!(Wf::OwnerKey.dir(@env))
    @clock = Wf::FakeClock.new
    @stores = {}
    config(%w[octocat])
  end

  def teardown = FileUtils.rm_rf(@tmp)

  def config(whitelist)
    path = Wf::Config.path(@env)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, %([hooks.fake]\nadapter = "#{FAKE}"\nwhitelist = #{JSON.generate(whitelist)}\n))
  end

  def signals(*list) = File.write(@env["WF_HOOK_FAKE_SCRIPT"], JSON.generate("poll" => { "signals" => list }))

  def store(name = "alpha")
    @stores[name] ||= begin
      root = File.join(@tmp, "roots", name)
      FileUtils.mkdir_p(File.join(root, "runs"))
      Wf::Projects.new(@env).note(Struct.new(:name, :state_root, :checkout).new(name, root, File.join(@tmp, name)))
      Wf::Store.new(root, clock: @clock)
    end
  end

  def append(run, type, payload, author: "runner") = store.append(run, type: type, author: author, payload: payload)

  # An agent's open question in run r-1 of project alpha, at seq 6.
  def asked(options: OPTIONS)
    append("r-1", "workflow.bound", { "workflow" => "fix", "digest" => "d" })
    append("r-1", "run.started", { "cause" => "start" })
    append("r-1", "principal.bound", { "role" => "owner", "key_id" => @key.key_id, "public_key" => @key.public_key })
    append("r-1", "step.entered", { "from" => nil, "to" => "build", "trigger" => "start", "turn" => 0, "script" => false })
    append("r-1", "turn.started", { "role" => "dev", "turn" => 1 })
    append("r-1", "question.asked", { "step" => "build", "turn" => 1, "text_ref" => store.put_blob("Tabs or spaces?"),
                                      "options" => options }, author: "agent:r-1/dev")
  end

  def comment(id, author, at, text: "comment #{id}", option: nil)
    { "key" => KEY, "kind" => "comment", "id" => id, "author" => author, "text" => text, "at" => "2026-12-10T10:#{at}Z",
      "url" => "#{URL}##{id}", "option" => option }
  end

  def up(comment_id, by, at, **more)
    { "key" => KEY, "kind" => "thumbs_up", "comment_id" => comment_id, "by" => by, "at" => "2026-12-10T10:#{at}Z", **more }
  end

  def option_comments = [comment("o1", "bot", "00:00", text: "1. Spaces", option: 1),
                         comment("o2", "bot", "00:01", text: "2. Tabs", option: 2)]

  def wf_poll(live: true)
    out = StringIO.new
    err = StringIO.new
    pass = -> { Wf::CLI.start(%w[hooks poll], env: @env, out: out, err: err, clock: @clock) }
    code = live ? store.hold_run("r-1") { pass.call } : pass.call
    [code, out.string, err.string]
  end

  def polls = File.readlines(@env["WF_HOOK_FAKE_LOG"]).map { |l| JSON.parse(l) }.select { |r| r["verb"] == "poll" }
  def state = Wf::Hooks::State.read("fake", @env)
  def answers = store.events("r-1").select { |e| e["type"] == "question.answered" }

  def test_a_comment_then_a_thumbs_up_on_an_option_is_a_signed_pick_with_the_note_and_via
    asked
    wf_poll # forwards; nothing to poll yet
    signals(*option_comments, comment("c1", "octocat", "02:00", text: "and fix .editorconfig"), up("o1", "octocat", "03:00"))
    assert_equal [0, "fake  forwarded 0, answered 1, closed 1\n", ""], wf_poll

    assert_equal [{ "key" => KEY, "ref" => "fake:#{KEY}" }], polls.last["items"]
    answer, = answers
    assert_equal({ "question" => "r-1:6", "text_ref" => answer["payload"]["text_ref"], "pick" => "Spaces",
                   "via" => { "hook" => "fake", "author" => "octocat", "url" => URL } }, answer["payload"])
    assert_equal "and fix .editorconfig", store.blob(answer["payload"]["text_ref"])
    projected = Wf::Signatures.project(store.events("r-1"))
    assert_empty projected.anomalies
    assert_equal({ hook: "fake", author: "octocat", url: URL }, projected.question[:via])

    # The next pass sees the same signals and records nothing twice.
    wf_poll
    assert_equal 1, answers.size
    assert_equal [], state.ignored
  end

  def test_a_thumbs_up_on_ones_own_comment_is_an_answer_outside_the_options
    asked
    wf_poll
    signals(*option_comments, comment("c1", "OctoCat", "02:00", text: "Neither: run the formatter."), up("c1", "octocat", "03:00"))
    wf_poll
    payload = answers.first["payload"]
    refute payload.key?("pick")
    assert_equal ["Neither: run the formatter.", "octocat"], [store.blob(payload["text_ref"]), payload.dig("via", "author")]
  end

  def test_a_bare_comment_answers_nothing_on_a_question_with_options
    asked
    wf_poll
    signals(*option_comments, comment("c1", "octocat", "02:00"))
    wf_poll
    assert_equal [[], []], [answers, state.ignored]
  end

  def test_a_bare_comment_answers_a_question_without_options
    asked(options: nil)
    wf_poll
    signals(comment("c1", "octocat", "02:00", text: "Port 8080."))
    wf_poll
    wf_poll
    assert_equal ["Port 8080."], answers.map { |e| store.blob(e["payload"]["text_ref"]) }
  end

  def test_an_answer_for_a_run_that_is_not_live_is_held_until_it_is
    asked
    wf_poll
    signals(*option_comments, up("o2", "octocat", "03:00"))
    @clock.sleep(60)
    assert_equal [0, "fake  forwarded 0, held 1\n", ""], wf_poll(live: false)
    assert_empty answers
    assert_equal({ "text" => "", "pick" => 2, "via" => { "hook" => "fake", "author" => "octocat", "url" => URL },
                   "at" => "2026-12-10T10:03:00Z", "since" => "2026-12-10T10:03:00Z" }, state.items[KEY]["pending"])

    # Once the run is live, the held answer is recorded and the hold cleared.
    wf_poll
    assert_equal ["Tabs"], answers.map { |e| e["payload"]["pick"] }
    refute state.items[KEY].key?("pending")
  end

  def test_another_persons_answer_after_a_held_one_is_noted_and_does_not_replace_it
    config(%w[octocat hubot])
    asked
    wf_poll
    signals(*option_comments, up("o2", "octocat", "03:00"))
    wf_poll(live: false)
    signals(*option_comments, up("o2", "octocat", "03:00"), up("o1", "hubot", "04:00"))
    wf_poll(live: false)
    assert_equal [{ "key" => KEY, "author" => "hubot", "why" => "an answer is already held", "at" => "2026-11-16T22:00:00Z" }],
                 state.ignored
    wf_poll
    assert_equal ["Tabs"], answers.map { |e| e["payload"]["pick"] }
  end

  def test_someone_not_on_the_whitelist_is_noted_once_and_answers_nothing
    asked
    wf_poll
    signals(*option_comments, up("o1", "mallory", "03:00"))
    @clock.sleep(30)
    wf_poll
    wf_poll
    assert_empty answers
    assert_equal [{ "key" => KEY, "author" => "mallory", "why" => "not on the whitelist", "at" => "2026-11-16T22:00:30Z" }],
                 state.ignored
    assert_equal ["Tabs or spaces?"], store.hold_run("r-1") { Wf::Views.asked_of_owner(store).map(&:question) }
  end

  def test_an_answer_to_a_question_answered_in_wf_is_noted
    asked
    wf_poll
    store.hold_run("r-1") { Wf::Actions::Reply.call(store: store, run: "r-1", text: "Spaces.", key: @key) }
    signals(*option_comments, up("o2", "octocat", "03:00"))
    wf_poll
    assert_equal 1, answers.size
    assert_equal ["the question was already answered"], state.ignored.map { |i| i["why"] }
  end

  def test_the_ignored_notes_keep_the_last_twenty
    asked
    wf_poll
    signals(*option_comments, *(1..25).map { |n| up("o1", "mallory#{n}", format("03:%02d", n)) })
    wf_poll
    assert_equal (6..25).map { |n| "mallory#{n}" }, state.ignored.map { |i| i["author"] }
  end

  # -- a deleted remote item (PROTOCOL.md: gone) --

  def answer_with(poll) = File.write(@env["WF_HOOK_FAKE_SCRIPT"], JSON.generate("poll" => poll))
  def forwards = File.readlines(@env["WF_HOOK_FAKE_LOG"]).map { |l| JSON.parse(l) }.count { |r| r["verb"] == "forward" }
  NOTE = "remote item deleted; no longer tracked"

  def test_a_gone_item_is_noted_once_and_tracked_no_more_and_its_question_stays_open
    asked
    wf_poll
    answer_with("signals" => [], "gone" => [KEY, "r-9:9@elsewhere"])
    assert_equal [0, "fake  forwarded 0\n", ""], wf_poll
    assert_equal [[KEY, nil, NOTE]], state.ignored.map { |i| i.values_at("key", "author", "why") }
    polled = polls.size
    2.times { assert_equal [0, "fake  forwarded 0\n", ""], wf_poll }
    assert_equal [polled, 1, 1, nil], [polls.size, forwards, state.ignored.size, state.error]
    assert_equal [KEY], state.items.keys
    question = Wf::Signatures.project(store.events("r-1")).question
    assert_equal ["r-1:6", nil], question.values_at(:id, :answer_seq)
  end

  def test_the_other_items_of_the_poll_carry_on
    asked
    wf_poll
    other = "r-2:6@alpha"
    Wf::Hooks::State.with("fake", @env) { |s| s.forwarded!(other, root: store.root, ref: "x", url: "u", at: "t") }
    answer_with("signals" => [*option_comments, up("o1", "octocat", "03:00")], "gone" => [other])
    assert_equal "fake  forwarded 0, answered 1, closed 1\n", wf_poll[1]
    assert_equal [other], state.ignored.map { |i| i["key"] }
  end

  # An answer already held was given before the item went: it is still recorded.
  def test_an_answer_held_on_a_gone_item_is_recorded_once_the_run_is_live
    asked
    wf_poll
    signals(*option_comments, up("o1", "octocat", "03:00"))
    wf_poll(live: false)
    answer_with("signals" => [], "gone" => [KEY])
    wf_poll(live: false)
    assert_equal 1, state.items[KEY].dig("pending", "pick")
    assert_equal "fake  forwarded 0, answered 1\n", wf_poll[1]
    assert_equal [1, false], [answers.size, state.items[KEY].key?("pending")]
  end

  # -- a held answer follows the person's latest choice until it is recorded --

  # An answer held: octocat's 👍 on option 2, and what else is reported then.
  def held(*more)
    asked
    wf_poll
    signals(*option_comments, up("o2", "octocat", "03:00"), *more)
    wf_poll(live: false)
    assert_equal 2, pending["pick"]
  end

  def pending = state.items[KEY]["pending"]
  def picks = answers.map { |e| e["payload"]["pick"] }

  def test_moving_the_thumbs_up_changes_a_held_answer
    held
    signals(*option_comments, comment("c1", "octocat", "04:00", text: "on reflection"), up("o1", "octocat", "05:00"))
    assert_equal "fake  forwarded 0\n", wf_poll(live: false)[1]
    assert_equal [1, "on reflection", "2026-12-10T10:05:00Z"], pending.values_at("pick", "text", "at")
    wf_poll
    assert_equal [["Spaces"], []], [picks, state.ignored]
  end

  # The pass that records it signs what the service says then.
  def test_a_thumbs_up_moved_as_the_run_comes_back_is_what_is_signed
    held
    signals(*option_comments, up("o1", "octocat", "05:00"))
    wf_poll
    assert_equal ["Spaces"], picks
  end

  def test_removing_the_thumbs_up_withdraws_a_held_answer
    held
    signals(*option_comments)
    wf_poll(live: false)
    assert_nil pending
    wf_poll
    assert_equal [[], []], [answers, state.ignored]
  end

  def test_a_thumbs_up_removed_as_the_run_comes_back_is_not_signed
    held
    signals(*option_comments)
    wf_poll
    assert_equal [[], nil], [answers, pending]
  end

  def test_removing_the_thumbs_up_leaves_another_persons
    config(%w[octocat hubot])
    held(up("o1", "hubot", "04:00"))
    signals(*option_comments, up("o1", "hubot", "04:00"))
    wf_poll
    assert_equal [["Spaces"], "hubot"], [picks, answers.first.dig("payload", "via", "author")]
  end

  def test_leaving_the_whitelist_drops_a_held_answer
    held
    config(%w[hubot])
    wf_poll
    assert_equal [[], nil], [answers, pending]
    assert_equal [["octocat", "not on the whitelist"]], state.ignored.map { |i| i.values_at("author", "why") }
  end

  def test_the_first_answer_recorded_stands
    held
    wf_poll
    signals(*option_comments, up("o1", "octocat", "05:00"))
    2.times { wf_poll }
    assert_equal ["Tabs"], picks
  end

  # What the service says now is not known: the answer waits for a poll that
  # can tell, whether or not its run is live.
  def test_a_held_answer_is_kept_and_not_recorded_while_its_item_cannot_be_read
    held
    bad = up("o1", "octocat", "yesterday")
    [{ "error" => "gh: HTTP 502" }, { "exit" => 1 }, { "signals" => [], "errors" => { KEY => "gh: HTTP 502" } },
     { "signals" => [bad] }, { "ok" => true }].each do |poll|
      answer_with(poll)
      [true, false].each { |live| assert_equal 1, wf_poll(live: live).first, poll.inspect }
      assert_equal [[], 2], [answers, pending["pick"]], poll.inspect
    end
    signals(*option_comments, up("o2", "octocat", "03:00"))
    wf_poll
    assert_equal ["Tabs"], picks
  end

  # A deleted item has no signals ever again; only the whitelist can change.
  def test_an_answer_held_on_a_gone_item_is_dropped_once_its_author_leaves_the_whitelist
    held
    answer_with("signals" => [], "gone" => [KEY])
    wf_poll(live: false)
    assert_equal 2, pending["pick"]
    config(%w[hubot])
    wf_poll
    assert_equal [[], nil], [answers, pending]
    assert_equal ["octocat", "held answer dropped: not on the whitelist"], state.ignored.last.values_at("author", "why")
  end

  def test_an_answer_held_on_an_item_found_gone_as_the_run_comes_back_is_recorded
    held
    answer_with("signals" => [], "gone" => [KEY])
    wf_poll
    assert_equal ["Tabs"], picks
  end

  # A gone item's answer waits for no poll.
  def test_an_answer_held_on_a_gone_item_is_recorded_though_the_poll_fails
    held
    answer_with("signals" => [], "gone" => [KEY])
    wf_poll(live: false)
    Wf::Hooks::State.with("fake", @env) { |s| s.forwarded!("r-2:6@alpha", root: store.root, ref: "x", url: "u", at: "t") }
    answer_with("error" => "gh: HTTP 502")
    wf_poll
    assert_equal ["Tabs"], picks
  end

  def test_the_holders_newer_thumbs_up_changes_a_held_answer_though_the_first_is_still_there
    held
    signals(up("o1", "OctoCat", "05:00"), *option_comments, up("o2", "octocat", "03:00"))
    2.times { wf_poll(live: false) }
    assert_equal [1, []], [pending["pick"], state.ignored]
    # Taking the newer one back leaves the first.
    signals(*option_comments, up("o2", "octocat", "03:00"))
    wf_poll(live: false)
    assert_equal 2, pending["pick"]
    signals(*option_comments, up("o2", "octocat", "03:00"), up("o1", "octocat", "06:00"))
    wf_poll
    assert_equal ["Spaces"], picks
  end

  def test_a_thumbs_up_in_place_when_the_hold_starts_does_not_change_it_until_it_is_the_one_left
    held(up("o1", "octocat", "04:00"))
    2.times { wf_poll(live: false) }
    assert_equal 2, pending["pick"]
    signals(*option_comments, up("o1", "octocat", "04:00"))
    wf_poll
    assert_equal ["Spaces"], picks
  end

  # octocat's bare comment, held: an answer to a question without options.
  def held_comment
    asked(options: nil)
    wf_poll
    signals(first_comment)
    wf_poll(live: false)
    assert_equal "Port 8080.", pending["text"]
  end

  def first_comment = comment("c1", "octocat", "02:00", text: "Port 8080.")
  def thanks = comment("c2", "octocat", "03:00", text: "thanks!")

  def test_the_holders_later_bare_comment_does_not_change_a_held_answer
    held_comment
    signals(first_comment, thanks)
    wf_poll(live: false)
    assert_equal ["Port 8080.", []], [pending["text"], state.ignored]
    wf_poll
    assert_equal ["Port 8080."], answers.map { |e| store.blob(e["payload"]["text_ref"]) }
    assert_equal [], state.ignored
  end

  def test_the_holders_thumbs_up_on_their_later_comment_changes_a_held_answer
    held_comment
    signals(first_comment, thanks, up("c2", "octocat", "04:00"), comment("c3", "octocat", "05:00"))
    2.times { wf_poll(live: false) }
    assert_equal "thanks!", pending["text"]
    # Taking it back leaves the first.
    signals(first_comment, thanks, comment("c3", "octocat", "05:00"))
    wf_poll(live: false)
    assert_equal "Port 8080.", pending["text"]
  end

  def test_deleting_the_held_comment_leaves_the_earliest_of_the_holders_others
    held_comment
    signals(thanks, comment("c3", "octocat", "05:00"))
    2.times { wf_poll(live: false) }
    assert_equal ["thanks!", "2026-12-10T10:03:00Z"], pending.values_at("text", "at")
  end

  # Whoever takes over holds as the first did.
  def test_the_earliest_remaining_answer_takes_over_from_a_holder_who_withdraws
    config(%w[octocat hubot monalisa])
    others = [up("o1", "hubot", "04:00"), up("o2", "hubot", "04:30"), up("o2", "monalisa", "05:00")]
    held(*others)
    signals(*option_comments, *others)
    2.times { wf_poll(live: false) }
    assert_equal ["hubot", 1], [pending.dig("via", "author"), pending["pick"]]
    signals(*option_comments, *others, up("o2", "hubot", "06:00"), up("o1", "octocat", "07:00"))
    wf_poll
    assert_equal [["Tabs"], "hubot"], [picks, answers.first.dig("payload", "via", "author")]
  end

  # Fizzy's 👍s first seen in one poll have one time, in any order.
  def test_equal_times_do_not_flip_a_held_answer
    asked
    wf_poll
    ups = %w[o1 o2].map { |id| up(id, "octocat", "03:00", "at_is_poll_time" => true) }
    held = [ups, ups.reverse, ups].map do |list|
      signals(*option_comments, *list)
      wf_poll(live: false)
      pending["pick"]
    end
    assert_equal 1, held.uniq.size
    late = [comment("o3", "bot", "00:02", text: "x", option: 2), *%w[o3 o1].map { |id| up(id, "octocat", "08:00") }]
    moved = [late, late.reverse].map do |list|
      signals(*option_comments, *list)
      wf_poll(live: false)
      pending["pick"]
    end
    assert_equal 1, moved.uniq.size
  end

  # The question ends while its held answer has been taken back: nothing is
  # dropped, so nothing is noted.
  def test_a_held_answer_withdrawn_before_its_question_ended_is_not_noted_as_dropped
    held
    append("r-1", "step.entered", { "from" => "build", "to" => "review", "trigger" => "done", "turn" => 1, "script" => false })
    signals(*option_comments)
    wf_poll
    assert_equal [nil, []], [pending, state.ignored]
  end

  # -- what a pass says it did --

  def test_an_answer_recorded_in_this_pass_is_counted
    asked
    wf_poll
    signals(*option_comments, up("o1", "octocat", "03:00"))
    assert_equal [0, "fake  forwarded 0, answered 1, closed 1\n", ""], wf_poll
    assert_equal [0, "fake  forwarded 0\n", ""], wf_poll
  end

  def test_an_answer_newly_held_is_counted_once_and_as_answered_when_recorded
    asked
    wf_poll
    signals(*option_comments, up("o1", "octocat", "03:00"))
    assert_equal "fake  forwarded 0, held 1\n", wf_poll(live: false)[1]
    assert_equal "fake  forwarded 0\n", wf_poll(live: false)[1]
    assert_equal "fake  forwarded 0, answered 1, closed 1\n", wf_poll[1]
  end

  def test_the_counts_come_in_order_and_those_above_0_only
    hook = Wf::Hooks::Hook.new(name: "fake", adapter: FAKE, whitelist: %w[octocat], settings: {})
    pass = Wf::Hooks::Pass.new(hook, env: @env, clock: @clock, key: @key)
    assert_equal ["forwarded 0", ""], [pass.did(always: "forwarded"), pass.did]
    pass.counts.update("closed" => 1, "held" => 1, "answered" => 2)
    assert_equal "forwarded 0, answered 2, held 1, closed 1", pass.did(always: "forwarded")
    assert_equal "answered 2, held 1, closed 1", pass.did
  end

  # Fizzy's 👍 has no time: its at is the poll's, flagged at_is_poll_time, and
  # wf keeps the first one it saw, so a comment made after a 👍 was first seen
  # is not that 👍's note. Whoever is whitelisted later can still answer with
  # a 👍 noted before.
  def test_a_thumbs_up_timed_by_the_poll_keeps_the_first_time_seen
    config(%w[hubot])
    asked
    wf_poll
    signals(*option_comments, up("o1", "octocat", "03:00", "at_is_poll_time" => true))
    wf_poll
    assert_equal({ "o1 octocat" => "2026-12-10T10:03:00Z" }, state.items[KEY]["first_seen"])

    config(%w[hubot octocat])
    signals(*option_comments, comment("c1", "octocat", "04:00", text: "after the 👍"),
            up("o1", "octocat", "05:00", "at_is_poll_time" => true))
    wf_poll
    assert_equal [["Spaces", ""]], answers.map { |e| [e["payload"]["pick"], store.blob(e["payload"]["text_ref"])] }
  end

  def test_a_thumbs_up_no_longer_reported_is_forgotten
    asked
    wf_poll
    signals(*option_comments, up("o1", "mallory", "03:00", "at_is_poll_time" => true))
    wf_poll
    signals(*option_comments)
    wf_poll
    refute state.items[KEY].key?("first_seen")
  end

  def test_a_poll_the_adapter_refuses_makes_the_hook_failing
    asked
    wf_poll
    File.write(@env["WF_HOOK_FAKE_SCRIPT"], JSON.generate("poll" => { "error" => "fake:r-1: gone" }))
    assert_equal [1, "fake  failing: fake:r-1: gone\n", ""], wf_poll
    assert_equal "fake:r-1: gone", state.error
  end

  def test_a_malformed_signal_makes_the_hook_failing_and_keeps_the_state
    asked
    wf_poll
    good = up("o1", "octocat", "03:00")
    [good.merge("at" => "yesterday"), good.except("comment_id"), comment("c1", 7, "01:00"),
     comment("c1", "octocat", "01:00", option: "1"), "junk"].each do |bad|
      signals(bad)
      code, out, = wf_poll
      assert_equal [1, "fake  failing: poll: not a signal: #{JSON.generate(bad)[0, 80]}\n"], [code, out]
      assert_equal [KEY], state.items.keys
    end
  end

  def test_signals_from_nobody_and_of_an_unknown_kind_are_left_alone
    asked
    wf_poll
    signals(*option_comments, comment("c1", nil, "01:00"), up("o1", nil, "02:00"), { "key" => KEY, "kind" => "wave" })
    assert_equal 0, wf_poll.first
    assert_equal [[], []], [answers, state.ignored]
  end

  def test_an_answer_to_a_question_whose_step_ended_is_noted
    asked
    wf_poll
    append("r-1", "step.entered", { "from" => "build", "to" => "review", "trigger" => "done", "turn" => 1, "script" => false })
    signals(*option_comments, up("o2", "octocat", "03:00"))
    2.times { wf_poll }
    assert_empty answers
    assert_equal ["the question was already closed"], state.ignored.map { |i| i["why"] }
  end

  def test_a_held_answer_is_not_recorded_once_its_question_is_answered_in_wf
    asked
    wf_poll
    signals(*option_comments, up("o2", "octocat", "03:00"))
    wf_poll(live: false)
    store.hold_run("r-1") { Wf::Actions::Reply.call(store: store, run: "r-1", text: "Spaces.", key: @key) }
    wf_poll
    assert_equal 1, answers.size
    refute state.items[KEY].key?("pending") # dropped and noted: hooks_close_test
  end

  # As a daemon started without a locale: the notes and the signals hold 👍.
  def test_signals_and_state_are_utf_8_whatever_the_locale
    asked
    wf_poll
    adapter = File.join(@tmp, "wf-hook-sh")
    poll = JSON.generate("signals" => [*option_comments, comment("c1", "hubot", "01:00", text: "👍?"), up("c1", "octocat", "02:00")])
    File.write(adapter, "#!/bin/sh\ncat >/dev/null\ncat <<'EOF'\n#{poll}\nEOF\n", perm: 0o755)
    hook = Wf::Hooks::Hook.new(name: "fake", adapter: adapter, whitelist: %w[octocat], settings: {})
    was = Encoding.default_external
    verbose, $VERBOSE = $VERBOSE, nil
    Encoding.default_external = Encoding::US_ASCII
    2.times { Wf::Hooks::Pass.new(hook, env: @env, clock: @clock, key: @key).run }
    assert_includes state.ignored.map { |i| i["why"] }, "a 👍 on another person's comment answers nothing"
  ensure
    Encoding.default_external = was if was
    $VERBOSE = verbose
  end

  OWNED = <<~RUBY
    agent :dev, launch: "claude"
    human :owner

    workflow :fix do
      step :build, by: :dev, prompt: "Implement the request."
    end
  RUBY

  # A 👍 on one's own comment, the whole way round: none of the options.
  def test_a_remote_answer_in_other_words_reaches_a_fake_agent
    play_remote(on: "c1") do |at|
      assert_includes at.adapter.prompts.last[:text],
                      "picked: other\nThe owner chose none of your options. Their answer: use two\n"
    end
  end

  # The whole way round: an agent asks, a pass forwards it to the fake
  # adapter, the owner's comment and 👍 come back on the next pass, and the
  # agent's next message is the pick with its note.
  def test_a_remote_pick_reaches_a_fake_agent
    play_remote(on: "o1") do |at|
      payload = at.events.find { |e| e["type"] == "question.answered" }["payload"]
      assert_equal ["Spaces", { "hook" => "fake", "author" => "octocat", "url" => "https://example.invalid/fake/#{@remote_key}" }],
                   payload.values_at("pick", "via")
      assert_includes at.adapter.prompts.last[:text],
                      "picked: Spaces\nThe owner picked option 1: Spaces (matches the repo).\nTheir note: use two\n"
      question = Wf::Views::Run.question(at.store, Wf::Signatures.project(at.events).closed_question)
      assert_includes Wf::Views::Run.question_rows(question).first, "picked: Spaces  via fake (octocat)"
    end
  end

  # A fake-agent run whose owner comments and 👍s comment `on` remotely.
  def play_remote(on:)
    ask = { "ask" => { "text" => "Tabs or spaces?", "options" => ["Spaces: matches the repo", "Tabs"] } }
    script = { "on_prompt" => [turn_with(ask), turn_with({ "post" => { "exit" => "done", "text" => "ok" } })],
               "owner" => { "on_question" => [[{ "wait" => 1 }]] } }
    with_tmp do |tmp|
      dir = File.join(tmp, "at")
      FileUtils.mkdir_p(dir)
      File.write(File.join(dir, "workflow.rb"), OWNED)
      File.write(File.join(dir, "script.yml"),
                 JSON.parse(JSON.generate({ "run" => { "workflow" => "fix", "request" => "do it" } }.merge(script))).to_yaml)
      work = File.join(tmp, "work")
      FileUtils.mkdir_p(work)
      at = AcceptanceRun.new(dir, work).call { |run| remote_owner(run, work, on) }
      assert_equal 0, at.rc
      assert_empty at.normalized_projection["anomalies"]
      yield at
    end
  end

  # On each tick once the agent has asked: a pass of the fake hook, as the
  # daemon would run, with the owner's comment and 👍 scripted from the
  # second pass on.
  def remote_owner(run, work, on)
    env = @env.merge("XDG_STATE_HOME" => File.join(work, "state"), "HOME" => work,
                     "WF_HOOK_FAKE_SCRIPT" => File.join(work, "script.json"))
    Wf::Projects.new(env).note(Struct.new(:name, :state_root, :checkout).new("demo", run.store.root, work))
    hook = Wf::Hooks::Hook.new(name: "fake", adapter: FAKE, whitelist: ["octocat"], settings: {})
    passes = 0
    ticks = 0
    run.clock.on_tick do
      raise "the agent was never answered" if (ticks += 1) > 500

      asked = run.store.events(AcceptanceRun::RUN).find { |e| e["type"] == "question.asked" } or next
      @remote_key = key = "#{AcceptanceRun::RUN}:#{asked["seq"]}@demo"
      if (passes += 1) == 2
        File.write(env["WF_HOOK_FAKE_SCRIPT"], JSON.generate("poll" => { "signals" => [
          { "key" => key, "kind" => "comment", "id" => "o1", "author" => "bot", "text" => "1. Spaces", "at" => "2026-12-10T10:00:00Z",
            "url" => "u", "option" => 1 },
          { "key" => key, "kind" => "comment", "id" => "c1", "author" => "octocat", "text" => "use two", "at" => "2026-12-10T10:01:00Z",
            "url" => "u", "option" => nil },
          { "key" => key, "kind" => "thumbs_up", "comment_id" => on, "by" => "octocat", "at" => "2026-12-10T10:02:00Z" }
        ] }))
      end
      Wf::Hooks::Pass.new(hook, env: env, clock: run.clock, key: run.owner_key).run if passes <= 3
    end
  end
end
