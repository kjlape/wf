# frozen_string_literal: true

require "test_helper"
require "support/acceptance"
require "open3"

# Trust and step hooks 04: a run waiting at an owner step goes out through a
# hook that sends steps (Hooks::Kinds::Step), and a 👍 on one of its exits
# there answers it, signed with via, as if the owner had typed wf answer. An
# item is for one visit to the step: what's said on it never answers another.
class HooksStepTest < Minitest::Test
  FAKE = File.expand_path("fixtures/wf-hook-fake", __dir__)
  QUESTION = "Deliver it, or send it back with changes?\n\nThe branch is `fix/copy`."
  KEY = "r-1:9@alpha"
  URL = "https://example.invalid/fake/#{KEY}"
  HOW = "👍 the answer you pick, below. To add a note, comment first, then 👍 the answer. " \
        "A comment without a 👍 does nothing."
  OWN = "a step is answered by a 👍 on one of its exits"

  def setup
    @tmp = File.realpath(Dir.mktmpdir("wf-hooks-step"))
    @env = { "XDG_STATE_HOME" => File.join(@tmp, "state"), "XDG_CONFIG_HOME" => File.join(@tmp, "config"),
             "HOME" => @tmp, "PATH" => ENV.fetch("PATH"), "LC_ALL" => "C.UTF-8",
             "WF_HOOK_FAKE_LOG" => File.join(@tmp, "log.jsonl"), "WF_HOOK_FAKE_SCRIPT" => File.join(@tmp, "script.json") }
    @key = Wf::OwnerKey.init!(Wf::OwnerKey.dir(@env))
    @clock = Wf::FakeClock.new
    config
  end

  def teardown = FileUtils.rm_rf(@tmp)

  def config(sends: %w[questions steps], adapter: FAKE, whitelist: %w[octocat])
    path = Wf::Config.path(@env)
    FileUtils.mkdir_p(File.dirname(path))
    sends = sends ? "sends = #{JSON.generate(sends)}\n" : ""
    File.write(path, %([hooks.fake]\nadapter = "#{adapter}"\nwhitelist = #{JSON.generate(whitelist)}\n#{sends}))
  end

  def script(**verbs) = File.write(@env["WF_HOOK_FAKE_SCRIPT"], JSON.generate(verbs))
  def signals(*list) = script(poll: { signals: list })

  def store = @store ||= Wf::Store.new(root_of("alpha"), clock: @clock)

  def root_of(name)
    File.join(@tmp, "roots", name).tap do |root|
      FileUtils.mkdir_p(File.join(root, "runs"))
      Wf::Projects.new(@env).note(Struct.new(:name, :state_root, :checkout).new(name, root, @tmp))
    end
  end

  # -- run r-1's log --

  def append(type, payload, author: "runner") = store.append("r-1", type: type, author: author, payload: payload)
  def blob(text) = store.put_blob(text)

  def started(key: @key)
    append("workflow.bound", { "workflow" => "gated", "digest" => "d" })
    append("run.started", { "cause" => "start", "request_ref" => blob("add a copy-to-clipboard button") })
    append("principal.bound", { "role" => "owner", "key_id" => key.key_id, "public_key" => key.public_key })
  end

  def enter(step, from:, exits: %w[done blocked], trigger: "done")
    append("step.entered", { "from" => from, "to" => step, "trigger" => trigger, "turn" => 0, "script" => false, "exits" => exits })
  end

  # The agent's step before the owner's, reported.
  def verified(from: nil, text: "412 tests, 0 failures")
    enter("verify", from: from)
    append("turn.started", { "role" => "dev", "turn" => 1 })
    append("step.reported", { "step" => "verify", "exit" => "done", "text_ref" => blob(text) }, author: "agent:r-1/dev")
    append("turn.ended", { "role" => "dev", "turn" => 1, "outcome" => "reported" })
  end

  # The run arrives at the owner step.
  def asks(from: "verify", question: QUESTION)
    enter("approve", from: from, exits: %w[approve changes])
    append("turn.started", { "role" => "owner", "turn" => 1, "prompt_ref" => blob(question) })
  end

  # Run r-1 waiting at its owner step, the visit opened by event 9.
  def waiting
    started
    verified
    asks
  end

  def answer(exit = "approve", **more)
    result = store.hold_run("r-1") { Wf::Actions::Answer.call(store: store, run: "r-1", exit: exit, text: "", key: @key, **more) }
    assert_instance_of Wf::Actions::Answer::Ok, result
  end

  # Run r-2 with an agent's open question, its event 6.
  def agent_asks
    add = ->(type, payload, author = "runner") { store.append("r-2", type: type, author: author, payload: payload) }
    add.("workflow.bound", { "workflow" => "fix", "digest" => "d" })
    add.("run.started", { "cause" => "start" })
    add.("principal.bound", { "role" => "owner", "key_id" => @key.key_id, "public_key" => @key.public_key })
    add.("step.entered", { "from" => nil, "to" => "build", "trigger" => "start", "turn" => 0, "script" => false })
    add.("turn.started", { "role" => "dev", "turn" => 1 })
    add.("question.asked", { "step" => "build", "turn" => 1, "text_ref" => blob("Tabs?"), "options" => [] }, "agent:r-2/dev")
  end

  # The runner takes the open step's answer and comes round to it again.
  def come_back
    append("turn.ended", { "role" => "owner", "turn" => 1, "outcome" => "reported" })
    verified(from: "approve", text: "413 tests, 0 failures")
    asks
  end

  def paused = append("run.paused", { "by" => "owner", "why" => "maintenance", "stop" => "s", "waiting" => "owner" })

  # -- what the service reports --

  def comment(id, author, at, text: "comment #{id}", option: nil, key: KEY)
    { "key" => key, "kind" => "comment", "id" => id, "author" => author, "text" => text, "at" => "2026-12-10T10:#{at}Z",
      "option" => option }
  end

  def up(comment_id, by, at, key: KEY)
    { "key" => key, "kind" => "thumbs_up", "comment_id" => comment_id, "by" => by, "at" => "2026-12-10T10:#{at}Z" }
  end

  def exits(key: KEY) = [comment("o1", "bot", "00:00", text: "1. approve", option: 1, key: key),
                         comment("o2", "bot", "00:01", text: "2. changes", option: 2, key: key)]

  def wf_poll(live: true)
    out = StringIO.new
    pass = -> { Wf::CLI.start(%w[hooks poll], env: @env, out: out, err: out, clock: @clock) }
    code = live ? store.hold_run("r-1") { pass.call } : pass.call
    [code, out.string]
  end

  def said = wf_poll.last
  def requests(verb) = File.readlines(@env["WF_HOOK_FAKE_LOG"], encoding: "UTF-8").map { |l| JSON.parse(l) }.select { |r| r["verb"] == verb }
  def outcomes = requests("close").map { |r| [r["item"]["key"], r["outcome"]["text"]] }
  def state = Wf::Hooks::State.read("fake", @env)
  def item(key = KEY) = state.items[key]
  def notes = state.ignored.map { |i| i.values_at("key", "author", "why") }
  def answers = store.events("r-1").select { |e| e["type"] == "step.reported" && e["author"] == "owner" }

  # -- going out --

  def test_an_owner_step_goes_out_only_where_the_hook_sends_steps
    waiting
    [nil, %w[questions]].each do |sends|
      config(sends: sends)
      assert_equal [0, "fake  forwarded 0\n"], wf_poll
    end
    config(sends: %w[steps])
    2.times { wf_poll }
    assert_equal [KEY], requests("forward").map { |r| r["item"]["key"] }
    assert_equal ["step", store.root, "fake:#{KEY}", URL], item.values_at("kind", "root", "ref", "url")
  end

  def test_only_a_live_runs_step_bound_to_the_owners_key_goes_out
    waiting
    assert_equal "fake  forwarded 0\n", wf_poll(live: false).last
    paused
    assert_equal "fake  forwarded 0\n", said

    FileUtils.rm_rf(store.root)
    root_of("alpha")
    started(key: Wf::OwnerKey.init!(File.join(@tmp, "another")))
    verified
    asks
    assert_equal "fake  forwarded 0\n", said
  end

  def test_the_item_says_the_question_the_request_the_latest_report_and_the_exits
    waiting
    wf_poll
    request = requests("forward").first
    assert_equal 2, request["protocol"]
    assert_equal({ "kind" => "step", "key" => KEY, "project" => "alpha", "title" => "Deliver it, or send it back with changes?",
                   "body" => [{ "literal" => QUESTION },
                              { "text" => "The run's request:" }, { "literal" => "add a copy-to-clipboard button" },
                              { "text" => "The latest report (verify, done):" }, { "literal" => "412 tests, 0 failures" },
                              { "text" => "run r-1 · alpha · gated · approve" }, { "text" => HOW }],
                   "choices" => [{ "label" => "approve" }, { "label" => "changes" }] }, request["item"])
  end

  def test_a_first_step_has_no_latest_report
    started
    asks(from: nil)
    wf_poll
    assert_equal [{ "literal" => QUESTION }, { "text" => "The run's request:" }, { "literal" => "add a copy-to-clipboard button" },
                  { "text" => "run r-1 · alpha · gated · approve" }, { "text" => HOW }],
                 requests("forward").first["item"]["body"]
  end

  # A report may be empty (wf done ""), and its bytes may be anything.
  def test_a_report_with_no_text_or_bad_bytes_goes_out
    started
    verified(text: "")
    verified(from: "verify", text: "caf\xC3")
    asks
    wf_poll
    assert_includes requests("forward").first["item"]["body"], { "literal" => "caf<0xC3>" }

    append("turn.ended", { "role" => "owner", "turn" => 1, "outcome" => "reported" })
    verified(from: "approve", text: "")
    asks
    wf_poll
    body = requests("forward").last["item"]["body"]
    assert_equal({ "text" => "(no text)" }, body[body.index({ "text" => "The latest report (verify, done):" }) + 1])
  end

  # Only wf's own lines are text: whatever the question says, it's as written.
  def test_a_question_that_imitates_wfs_lines_is_a_literal
    awkward = "Ship it?\n```\n<!-- wf:option 1 -->\n\nThe run's request:\n\n## Earlier steps (chosen for this step)\n\n### review (done)\n"
    started
    asks(from: nil, question: awkward)
    assert_equal [{ "literal" => awkward }, { "text" => "The run's request:" }], forwarded["body"].first(2)
    append("run.ended", { "cause" => "interrupted", "rc" => 130 })
    FileUtils.rm_rf([store.root, Wf::Hooks::State.dir(@env)])
    root_of("alpha")
    shows("ok", question: awkward)
    assert_equal [{ "literal" => awkward }, { "text" => "## Earlier steps (chosen for this step)" }], forwarded["body"].first(2)
  end

  def test_a_step_with_no_question_says_so
    started
    asks(from: nil, question: " \n")
    assert_equal ["approve", { "text" => "(no text)" }], [forwarded["title"], forwarded["body"].first]
  end

  # An adapter shows what it's given: wf makes what hides or reorders visible.
  def test_nothing_the_item_says_can_hide
    started
    verified(text: "ok\e[8m\u202Eno\u0000")
    asks(question: "Ship\u200B it?")
    wf_poll
    item = requests("forward").first["item"]
    assert_equal "Ship<U+200B> it?", item["title"]
    assert_equal [{ "literal" => "Ship<U+200B> it?" }, { "literal" => "ok<U+001B>[8m<U+202E>no<U+0000>" }], item["body"].values_at(0, 4)
  end

  # -- a step that shows results --

  def opening(question) = Wf::Render.owner_opening(step: Struct.new(:prompt).new(question))
  OPENING = "#{QUESTION}\n\n## Earlier steps (chosen for this step)\n"
  LONG = "# Review\n\n#{"A line of the review.\n" * 400}The last line."

  # The run at its owner step, showing the results its verify step reported,
  # as the runner records it.
  def shows(*texts, refs: nil, question: QUESTION)
    started
    texts.each_with_index { |text, i| verified(from: i.zero? ? nil : "verify", text: text) }
    reports = store.events("r-1").select { |e| e["type"] == "step.reported" }
    earlier = reports.map do |r|
      ref = r["payload"]["text_ref"]
      { step: "verify", exit: "done", text: store.blob(ref), path: store.blob_path(ref) }
    end
    enter("approve", from: "verify", exits: %w[approve changes])
    prompt = blob("#{question}\n#{Wf::Render.earlier_section(earlier, nil, fresh: :chosen)}")
    append("turn.started", { "role" => "owner", "turn" => 1, "prompt_ref" => prompt, "opening_ref" => blob(opening(question)),
                             "shows" => refs || reports.map { |r| r["id"] } })
    reports.map { |r| r["payload"]["text_ref"] }
  end

  def forwarded
    wf_poll
    requests("forward").last["item"]
  end

  def assert_short(item)
    assert_equal [[{ "text" => "This is too long to show here, so it can't be answered here. Answer it in wf: " \
                               "wf answer --run r-1@alpha approve|changes" }], []], item.values_at("body", "choices")
  end

  # wf's own prompt opens a long result and names its file; the item has it all.
  def test_the_results_a_step_shows_are_shown_whole
    shows(LONG, "ok\u202E")
    item = forwarded
    assert_equal "Deliver it, or send it back with changes?", item["title"]
    assert_equal [{ "literal" => QUESTION }, { "text" => "## Earlier steps (chosen for this step)" },
                  { "text" => "### verify (done)" }, { "literal" => LONG },
                  { "text" => "### verify (done)" }, { "literal" => "ok<U+202E>" },
                  { "text" => "The run's request:" }, { "literal" => "add a copy-to-clipboard button" },
                  { "text" => "The latest report (verify, done):" }, { "literal" => "ok<U+202E>" },
                  { "text" => "run r-1 · alpha · gated · approve" }, { "text" => HOW }], item["body"]
    assert_equal 2, item["choices"].size
    refute_includes JSON.generate(item), @tmp
  end

  def test_a_long_request_and_latest_report_are_shown_whole
    started
    verified(text: LONG)
    asks
    assert_includes forwarded["body"], { "literal" => LONG }
  end

  # wf shows all of a result or none of it.
  def test_a_step_with_a_result_wf_cannot_read_whole_goes_out_without_exits
    { "gone" => ->(path) { File.delete(path) },
      "cut short" => ->(path) { File.truncate(path, 100) } }.each do |what, harm|
      ref, = shows(LONG, "ok")
      harm.call(store.blob_path(ref))
      item = forwarded
      assert_equal "Deliver it, or send it back with changes?", item["title"], what
      assert_short(item)
      signals(*exits, up("o1", "octocat", "03:00"))
      wf_poll
      assert_empty answers, what
      FileUtils.rm_rf([store.root, @env["WF_HOOK_FAKE_SCRIPT"], Wf::Hooks::State.dir(@env)])
      root_of("alpha")
    end
  end

  # What fails for now (too many open files, say) is tried again, not posted
  # short for good. A directory stands in for the blob.
  def test_a_step_wf_cannot_read_now_is_not_forwarded_until_it_can
    { "a result" => ->(refs) { refs.first }, "the question" => ->(_) { blob(OPENING) },
      "the prompt" => ->(_) { store.events("r-1").last.dig("payload", "prompt_ref") } }.each do |what, which|
      path = store.blob_path(which.call(shows(LONG, "ok")))
      text = File.binread(path)
      File.delete(path) && Dir.mkdir(path)
      assert_equal [0, "fake  forwarded 0; not forwarded: cannot read run r-1: Is a directory @ io_fread - #{path}\n"], wf_poll, what
      assert_equal [{}, %w[r-1:13@alpha]], [state.items, state.not_forwarded.keys]

      Dir.rmdir(path) && File.binwrite(path, text)
      assert_equal 2, forwarded["choices"].size, what

      # One already out isn't called not forwarded.
      File.delete(path) && Dir.mkdir(path)
      assert_equal [0, "fake  forwarded 0\n"], wf_poll, what
      FileUtils.rm_rf([store.root, Wf::Hooks::State.dir(@env)])
      root_of("alpha")
    end
  end

  def test_a_step_that_shows_a_report_the_log_lacks_goes_out_without_exits
    shows("ok", refs: ["r-1:99"])
    assert_short(forwarded)
  end

  def test_a_step_whose_latest_report_wf_cannot_read_goes_out_without_exits
    waiting
    File.delete(store.blob_path(Digest::SHA256.hexdigest("412 tests, 0 failures")))
    assert_short(forwarded)
  end

  def test_a_step_whose_question_wf_cannot_read_goes_out_under_the_steps_name_without_exits
    waiting
    File.delete(store.blob_path(Digest::SHA256.hexdigest(QUESTION)))
    assert_equal "approve", forwarded["title"]
    assert_short(forwarded)
  end

  # Its log, from an older wf, has only the prompt, which cuts the result.
  def test_a_step_an_older_wf_asked_goes_out_without_exits_if_it_cuts_a_result
    section = ->(text) { Wf::Render.earlier_section([{ step: "verify", exit: "done", text: text, path: "/blobs/x" }], nil, fresh: :chosen) }
    started
    verified
    asks(question: "#{QUESTION}\n#{section.(LONG)}")
    item = forwarded
    assert_equal "Deliver it, or send it back with changes?", item["title"]
    assert_short(item)

    answer
    come_back_to = "#{QUESTION}\n#{section.("ok")}"
    append("turn.ended", { "role" => "owner", "turn" => 1, "outcome" => "reported" })
    verified(from: "approve")
    asks(question: come_back_to)
    assert_equal({ "literal" => come_back_to }, forwarded["body"].first)
  end

  def test_an_agents_question_and_an_owners_step_go_out_side_by_side
    waiting
    agent_asks
    store.hold_run("r-2") { assert_equal [0, "fake  forwarded 2\n"], wf_poll }
    assert_equal({ "r-2:6@alpha" => 1, KEY => 2 },
                 requests("forward").to_h { |r| [(r["question"] || r["item"])["key"], r["protocol"]] })
    store.hold_run("r-2") { wf_poll }
    assert_equal [[1, ["r-2:6@alpha"]], [2, [KEY]]], requests("poll").last(2).map { |r| [r["protocol"], r["items"].map { |i| i["key"] }] }
  end

  # -- coming back --

  def test_a_thumbs_up_on_an_exit_answers_the_step_signed_with_via
    waiting
    wf_poll
    signals(*exits, up("o1", "octocat", "03:00"))
    assert_equal [0, "fake  forwarded 0, answered 1, closed 1\n"], wf_poll

    answer, = answers
    assert_equal({ "step" => "approve", "exit" => "approve", "text_ref" => Digest::SHA256.hexdigest(""),
                   "via" => { "hook" => "fake", "author" => "octocat", "url" => URL } }, answer["payload"])
    projected = Wf::Signatures.project(store.events("r-1"))
    assert_empty projected.anomalies
    assert_equal "approve", projected.report["exit"]
    out = StringIO.new
    Wf::CLI.start(%w[show r-1], env: { **@env, "WF_STATE_DIR" => store.root }, cwd: @tmp, out: out, err: out, clock: @clock)
    assert_match(/approve +human owner +done +approve  via fake \(octocat\)/, out.string)

    wf_poll
    assert_equal [1, []], [answers.size, state.ignored]
  end

  def test_earlier_comments_are_the_answers_text_and_later_ones_are_not
    waiting
    wf_poll
    signals(*exits, comment("c1", "octocat", "01:00", text: "Rename copyBtn."), comment("c2", "mallory", "01:30"),
            comment("c3", "OctoCat", "02:00", text: "And add a test."), up("o2", "octocat", "03:00"),
            comment("c4", "octocat", "04:00", text: "Thanks!"))
    wf_poll
    payload = answers.first["payload"]
    assert_equal ["changes", "Rename copyBtn.\n\nAnd add a test."], [payload["exit"], store.blob(payload["text_ref"])]
  end

  def test_a_thumbs_up_on_ones_own_comment_answers_nothing_and_is_noted
    waiting
    wf_poll
    said = comment("c1", "octocat", "01:00", text: "Looks good, ship it.")
    signals(*exits, said, up("c1", "OctoCat", "02:00"))
    2.times { wf_poll }
    assert_equal [[], [[KEY, "OctoCat", OWN]]], [answers, notes]

    # Nor does it stand in the way of one on an exit, later.
    signals(*exits, said, up("c1", "OctoCat", "02:00"), up("o1", "octocat", "03:00"))
    wf_poll
    assert_equal [["approve"], 1], [answers.map { |e| e["payload"]["exit"] }, state.ignored.size]
  end

  def test_a_bare_comment_answers_nothing
    waiting
    wf_poll
    signals(*exits, comment("c1", "octocat", "01:00", text: "approve"))
    wf_poll
    assert_equal [[], []], [answers, state.ignored]
  end

  def test_someone_not_on_the_whitelist_answers_nothing
    waiting
    wf_poll
    signals(*exits, up("o1", "mallory", "01:00"), comment("c1", "mallory", "02:00"), up("c1", "mallory", "03:00"), up("o3", "octocat", "04:00"))
    wf_poll
    assert_empty answers
    assert_equal [[KEY, "mallory", "not on the whitelist"]] * 3, notes
  end

  def test_a_name_that_only_looks_alike_is_not_on_the_whitelist
    config(whitelist: %w[kim@example.com])
    waiting
    wf_poll
    alike = "\u212Aim@example.com"
    signals(*exits, comment("c1", alike, "01:00"), up("c1", alike, "02:00"), up("o1", alike, "03:00"))
    wf_poll
    assert_equal [[], [[KEY, alike, "not on the whitelist"]] * 3], [answers, notes]
  end

  # -- one visit, one item --

  def test_the_next_visit_to_the_step_is_a_new_item_and_the_old_ones_thumbs_up_is_late
    waiting
    wf_poll
    answer("changes")
    come_back
    signals(*exits, up("o1", "octocat", "03:00"))
    wf_poll
    second = "r-1:17@alpha"
    assert_equal [KEY, second], requests("forward").map { |r| r["item"]["key"] }
    assert_equal [[KEY, "octocat", "the step was already answered"]], notes
    assert_equal [[KEY, "Answered in wf."]], outcomes
    assert_equal %w[changes], answers.map { |e| e["payload"]["exit"] }

    # Its own 👍 answers it, whatever the old item says.
    signals(*exits, up("o1", "octocat", "03:00"), *exits(key: second), up("o2", "octocat", "04:00", key: second))
    wf_poll
    assert_equal %w[changes changes], answers.map { |e| e["payload"]["exit"] }
    assert item(second)["closed_at"]
    assert_equal URL.sub(KEY, second), answers.last.dig("payload", "via", "url")
  end

  # The run comes round to the step while an answer to the first visit is
  # held: the answer is dropped with its visit.
  def test_a_held_answer_is_never_recorded_on_the_next_visit
    waiting
    wf_poll
    signals(*exits, up("o1", "octocat", "03:00"))
    wf_poll(live: false)
    assert_equal 1, item.dig("pending", "pick")
    answer("changes")
    come_back
    wf_poll
    assert_equal %w[changes], answers.map { |e| e["payload"]["exit"] }
    refute item.key?("pending")
    assert_equal [[KEY, "octocat", "held answer dropped: the step was answered in wf"]], notes
    assert_nil Wf::Signatures.project(store.events("r-1")).report
  end

  # The visit ends between the pass reading it as open and recording.
  def test_an_answer_whose_visit_ends_as_it_is_recorded_is_noted_and_not_recorded
    waiting
    wf_poll
    signals(*exits, up("o1", "octocat", "03:00"))
    real = Wf::Actions::Answer.method(:call)
    test = self
    racing = lambda do |**opts|
      real.call(**opts.slice(:store, :run, :text, :key), exit: "changes")
      test.come_back
      real.call(**opts)
    end
    stubbed(racing) { wf_poll }
    assert_equal %w[changes], answers.map { |e| e["payload"]["exit"] }
    assert_equal "wf: step approve is no longer waiting for that answer in run r-1.", notes.first.last
    refute item.key?("pending")
  end

  # Actions::Answer.call as the block's, for a race inside it.
  def stubbed(answer)
    actions = Wf::Actions::Answer.singleton_class
    actions.alias_method(:real_call, :call)
    actions.remove_method(:call)
    actions.define_method(:call) { |**opts| answer.call(**opts) }
    yield
  ensure
    actions.remove_method(:call)
    actions.alias_method(:call, :real_call)
    actions.remove_method(:real_call)
  end

  # -- a run that isn't live --

  def test_a_paused_runs_answer_is_held_and_recorded_once_live
    waiting
    wf_poll
    paused
    signals(*exits, up("o2", "octocat", "03:00"))
    assert_equal "fake  forwarded 0, held 1\n", wf_poll(live: false).last

    # It follows its author's latest choice until then.
    signals(*exits, up("o1", "octocat", "04:00"))
    wf_poll(live: false)
    assert_equal [[], 1], [answers, item.dig("pending", "pick")]
    append("run.resumed", { "by" => "owner" })
    append("run.started", { "cause" => "resume" })
    wf_poll
    assert_equal [%w[approve], false], [answers.map { |e| e["payload"]["exit"] }, item.key?("pending")]
  end

  # A pausing runner's last moments: paused in its log, its lock still held.
  def test_a_paused_runs_answer_is_held_though_its_lock_is
    waiting
    wf_poll
    paused
    signals(*exits, up("o1", "octocat", "03:00"))
    assert_equal "fake  forwarded 0, held 1\n", said
    assert_equal [[], []], [answers, notes]
  end

  def test_an_answer_whose_run_pauses_as_it_is_recorded_is_held
    waiting
    wf_poll
    signals(*exits, up("o1", "octocat", "03:00"))
    real = Wf::Actions::Answer.method(:call)
    test = self
    stubbed(->(**opts) { test.paused && real.call(**opts) }) { wf_poll }
    assert_equal [[], [], 1], [answers, notes, item.dig("pending", "pick")]
  end

  def test_a_thumbs_up_taken_back_before_the_run_is_live_is_not_recorded
    waiting
    wf_poll
    signals(*exits, up("o1", "octocat", "03:00"))
    wf_poll(live: false)
    signals(*exits)
    wf_poll
    assert_equal [[], false], [answers, item.key?("pending")]
  end

  # A pass that can't write the answer now leaves it for the next.
  def test_an_answer_wf_cannot_write_now_is_recorded_by_a_later_pass
    waiting
    wf_poll
    signals(*exits, up("o1", "octocat", "03:00"))
    wf_poll(live: false)
    failed = Wf::Actions::Answer::Rejected.new(Wf::WritePath::STORE_FAILED, "wf: could not record the answer")
    stubbed(->(**) { failed }) { wf_poll }
    assert_equal [[], 1], [notes, item.dig("pending", "pick")]
    wf_poll
    assert_equal 1, answers.size
  end

  # A detach is the run stopping here and the daemon carrying it on: the visit
  # has no second turn.started.
  def test_a_run_detached_to_the_daemon_keeps_its_item
    waiting
    wf_poll
    append("run.detached", { "by" => "owner", "via" => "command", "waiting" => "owner" })
    wf_poll(live: false)
    append("run.started", { "cause" => "resume" })
    wf_poll
    assert_equal [[KEY], []], [requests("forward").map { |r| r["item"]["key"] }, requests("close")]
    signals(*exits, up("o1", "octocat", "03:00"))
    wf_poll
    assert_equal 1, answers.size
  end

  def test_an_item_whose_projects_root_moved_still_takes_its_answer
    waiting
    wf_poll
    Wf::Hooks::State.with("fake", @env) { |s| s.items[KEY]["root"] = File.join(@tmp, "gone", "alpha") }
    signals(*exits, up("o1", "octocat", "03:00"))
    wf_poll
    assert_equal [1, 1], [answers.size, requests("forward").size]
  end

  # -- the end --

  def closed_text
    wf_poll
    requests("close").last&.dig("outcome", "text")
  end

  def test_each_way_a_step_ends_closes_the_item_in_the_approved_words
    { "Answered in wf." => -> { answer },
      "Answered via fizzy: picked approve." => -> { answer(via: { hook: "fizzy", author: "someone", url: nil }) },
      "Answered via fake (octocat): picked changes." => -> { signals(*exits, up("o2", "octocat", "03:00")) },
      "Closed: the run ended (interrupted) before an answer." => -> { append("run.ended", { "cause" => "interrupted", "rc" => 130 }) } }
      .each do |text, how|
        waiting
        wf_poll
        how.call
        assert_equal text, closed_text
        assert item["closed_at"]
        FileUtils.rm_rf([store.root, @env["WF_HOOK_FAKE_SCRIPT"], Wf::Hooks::State.dir(@env)])
        root_of("alpha")
      end
  end

  def test_an_answer_held_when_the_run_ends_is_dropped_and_one_given_after_is_late
    waiting
    wf_poll
    signals(*exits, up("o1", "octocat", "03:00"))
    wf_poll(live: false)
    append("run.ended", { "cause" => "interrupted", "rc" => 130 })
    wf_poll(live: false)
    assert_equal [[KEY, "octocat", "held answer dropped: the run ended"]], notes

    Wf::Hooks::State.with("fake", @env) { |s| s.items[KEY].delete("closed_at") }
    wf_poll(live: false)
    assert_equal [[KEY, "octocat", "the step already ended"], []], [notes.last, answers]
  end

  # A paused or stale run's step has not ended.
  def test_a_step_whose_run_is_paused_or_stale_stays_open
    waiting
    wf_poll
    wf_poll(live: false)
    paused
    assert_nil closed_text
    append("run.ended", { "cause" => "interrupted", "rc" => 130 })
    assert_equal "Closed: the run ended (interrupted) before an answer.", closed_text
  end

  def test_a_step_answered_and_left_before_the_pass_closes_as_answered
    waiting
    wf_poll
    answer
    append("turn.ended", { "role" => "owner", "turn" => 1, "outcome" => "reported" })
    enter("deliver", from: "approve")
    append("run.ended", { "cause" => "done", "rc" => 0 })
    assert_equal "Answered in wf.", closed_text
  end

  def test_a_forged_answer_does_not_close_the_item
    waiting
    wf_poll
    append("step.reported", { "step" => "approve", "exit" => "approve", "text_ref" => blob("x") }, author: "owner")
    append("step.entered", { "from" => "approve", "to" => "deliver", "trigger" => "approve", "turn" => 1 }, author: "agent:r-1/dev")
    assert_nil closed_text
  end

  def test_a_hook_that_no_longer_sends_steps_still_takes_the_open_ones_answers
    waiting
    wf_poll
    config(sends: %w[questions])
    signals(*exits, up("o1", "octocat", "03:00"))
    assert_equal [0, "fake  forwarded 0, answered 1, closed 1\n"], wf_poll
  end

  # -- a post changed after it was sent --

  EDITED = "Edited: a post here was changed or deleted after wf sent it. Nothing was answered. A new one follows."
  EDITED_LAST = "Edited: a post here was changed or deleted after wf sent it. Nothing was answered. Answer it in wf."
  WHY_EDITED = "a post was changed or deleted"
  AS_SENT = { "item" => "as sent", "option 1" => "as sent", "option 2" => "as sent" }.freeze

  # What the service reports where wf's posts on an item say this now.
  def reads(posts, *signals, key: KEY)
    script(poll: { signals: signals, posts: { key => posts } })
  end

  def edited(*signals, **) = reads(AS_SENT.merge("option 1" => "edited"), *signals, **)

  def test_a_thumbs_up_where_a_post_was_changed_or_deleted_answers_nothing_and_a_new_item_follows
    { "an exit" => AS_SENT.merge("option 1" => "edited"), "another exit" => AS_SENT.except("option 2"),
      "its body" => AS_SENT.merge("item" => "edited") }.each do |what, posts|
      waiting
      wf_poll
      reads(posts, *exits, up("o1", "octocat", "03:00"))
      assert_equal [0, "fake  forwarded 0, closed 1\n"], wf_poll, what
      assert_equal [[], [[KEY, EDITED]], [[KEY, "octocat", WHY_EDITED]]], [answers, outcomes, notes], what

      # The same step, asked anew; what's said on the old item is no more read.
      wf_poll
      fresh = "r-1:9.2@alpha"
      first, second = requests("forward").map { |r| r["item"] }
      assert_equal [fresh, first.except("key")], [second["key"], second.except("key")], what
      assert_equal [fresh], requests("poll").last["items"].map { |i| i["key"] }
      signals(*exits(key: fresh), up("o2", "octocat", "04:00", key: fresh))
      assert_equal [0, "fake  forwarded 0, answered 1, closed 1\n"], wf_poll, what
      assert_equal [%w[changes], [fresh, "Answered via fake (octocat): picked changes."]],
                   [answers.map { |e| e["payload"]["exit"] }, outcomes.last]
      assert_equal URL.sub(KEY, fresh), answers.last.dig("payload", "via", "url")
      FileUtils.rm_rf([store.root, @env["WF_HOOK_FAKE_SCRIPT"], @env["WF_HOOK_FAKE_LOG"], Wf::Hooks::State.dir(@env)])
      root_of("alpha")
    end
  end

  def test_the_notes_name_the_run_of_an_item_sent_anew
    waiting
    wf_poll
    edited(*exits, up("o1", "octocat", "03:00"))
    2.times { wf_poll }
    signals(*exits(key: "r-1:9.2@alpha"), up("o1", "mallory", "04:00", key: "r-1:9.2@alpha"))
    wf_poll
    out = StringIO.new
    Wf::CLI.start(%w[hooks], env: @env, out: out, err: out, clock: @clock)
    assert_includes out.string, "ignored: octocat on r-1@alpha (#{WHY_EDITED})"
    assert_includes out.string, "ignored: mallory on r-1@alpha (not on the whitelist)"
  end

  # An edit is nobody's answer: only a 👍 is checked.
  def test_an_edit_without_a_thumbs_up_changes_nothing
    waiting
    wf_poll
    edited(*exits, up("o1", "mallory", "02:00"), comment("c1", "octocat", "03:00"))
    2.times { wf_poll }
    assert_equal [[], 1], [requests("close"), requests("forward").size]
  end

  # Somebody else's posts are theirs to edit: the adapter reports only wf's.
  def test_posts_that_cannot_be_told_are_no_edit_and_the_next_pass_tries_again
    waiting
    wf_poll
    [{}, { KEY => nil }, { KEY => "?" }, "?"].each do |posts|
      script(poll: { signals: [*exits, up("o1", "octocat", "03:00")], posts: posts })
      assert_equal [0, "fake  forwarded 0\n"], wf_poll
      assert_equal [[], [], []], [answers, notes, requests("close")]
      refute item.key?("pending")
    end
    signals(*exits, up("o1", "octocat", "03:00"))
    wf_poll
    assert_equal 1, answers.size
  end

  def test_only_an_item_with_exits_is_asked_what_its_posts_say
    waiting
    agent_asks
    store.hold_run("r-2") { 2.times { wf_poll } }
    assert_equal [[{ "key" => "r-2:6@alpha", "ref" => "fake:r-2:6@alpha" }],
                  [{ "key" => KEY, "ref" => "fake:#{KEY}", "kind" => "step", "posts" => true }]], requests("poll").last(2).map { |r| r["items"] }
  end

  def test_a_held_answer_is_dropped_once_a_post_is_changed
    waiting
    wf_poll
    paused
    signals(*exits, up("o1", "octocat", "03:00"))
    wf_poll(live: false)
    assert_equal 1, item.dig("pending", "pick")

    # What can't be told drops nothing.
    script(poll: { signals: [*exits, up("o1", "octocat", "03:00")], posts: {} })
    wf_poll(live: false)
    assert_equal 1, item.dig("pending", "pick")

    edited(*exits, up("o1", "octocat", "03:00"))
    assert_equal "fake  forwarded 0, closed 1\n", wf_poll(live: false).last
    refute item.key?("pending")
    assert_equal [[KEY, EDITED]], outcomes
    assert_equal [[KEY, "octocat", "held answer dropped: #{WHY_EDITED}"]], notes

    append("run.resumed", { "by" => "owner" })
    append("run.started", { "cause" => "resume" })
    wf_poll
    assert_equal [[KEY, "r-1:9.2@alpha"], []], [requests("forward").map { |r| r["item"]["key"] }, answers]
  end

  # It was checked by every poll that read it.
  def test_an_answer_held_on_an_item_since_deleted_is_recorded
    waiting
    wf_poll
    signals(*exits, up("o1", "octocat", "03:00"))
    wf_poll(live: false)
    script(poll: { signals: [], gone: [KEY] })
    wf_poll(live: false)
    wf_poll
    assert_equal 1, answers.size
  end

  def test_a_step_answered_in_wf_is_answered_whatever_was_edited
    waiting
    wf_poll
    answer("changes")
    edited(*exits, up("o1", "octocat", "03:00"))
    2.times { wf_poll }
    assert_equal [[[KEY, "Answered in wf."]], 1], [outcomes, requests("forward").size]
  end

  # As it's answered in wf between the 👍 being read and the item closing.
  def test_a_step_answered_in_wf_before_the_edited_item_closes_is_answered
    waiting
    wf_poll
    script(poll: { signals: [*exits, up("o1", "octocat", "03:00")], posts: { KEY => {} } }, close: { error: "HTTP 502" })
    wf_poll
    answer("changes")
    signals
    2.times { wf_poll }
    assert_equal [KEY, "Answered in wf."], outcomes.last
    assert_equal [KEY], requests("forward").map { |r| r["item"]["key"] }
  end

  # Somebody who goes on editing can't have wf post for ever.
  def test_a_step_is_sent_anew_three_times_at_most
    waiting
    wf_poll
    [KEY, "r-1:9.2@alpha", "r-1:9.3@alpha", "r-1:9.4@alpha"].each do |key|
      assert_equal [key], state.tracked.keys
      edited(*exits(key: key), up("o1", "octocat", "03:00", key: key), key: key)
      2.times { wf_poll }
    end
    assert_equal [0, "fake  forwarded 0; not forwarded: its posts were changed 4 times; answer it in wf\n"], wf_poll
    assert_equal [EDITED, EDITED, EDITED, EDITED_LAST], outcomes.map(&:last)
    assert_equal [4, [], ["r-1:9@alpha"]], [requests("forward").size, answers, state.not_forwarded.keys]

    # The next visit starts over.
    answer("changes")
    come_back
    script
    wf_poll
    assert_equal [{}, "r-1:17@alpha"], [state.not_forwarded, requests("forward").last["item"]["key"]]
  end

  # The question itself isn't an event of any of those.
  def test_a_hook_that_no_longer_sends_steps_sends_no_new_one
    waiting
    wf_poll
    config(sends: %w[questions])
    edited(*exits, up("o1", "octocat", "03:00"))
    2.times { wf_poll }
    assert_equal [[[KEY, EDITED_LAST]], 1], [outcomes, requests("forward").size]
  end

  # One sent by an older wf has nothing to compare: it's sent again, under its
  # own key, so that its adapter says what its posts read.
  def test_an_item_sent_before_its_posts_were_kept_is_sent_again_before_it_is_answered
    waiting
    wf_poll
    Wf::Hooks::State.with("fake", @env) { |s| s.items[KEY].delete("posts") }
    signals(*exits, up("o1", "octocat", "03:00"))
    wf_poll(live: false)
    assert_equal [[], false], [answers, item.key?("pending")]
    assert_equal [0, "fake  forwarded 1, answered 1, closed 1\n"], wf_poll
    assert_equal [KEY, KEY], requests("forward").map { |r| r["item"]["key"] }
  end

  # wf takes nothing it can't check.
  def test_an_adapter_that_does_not_say_what_its_posts_read_gets_no_answer
    waiting
    [nil, {}, { "item" => "x", "option 1" => "x" }, AS_SENT.merge("option 2" => nil)].each do |posts|
      script(forward: { ref: "example/inbox#12", url: "u", **(posts ? { posts: posts } : {}) },
             poll: { signals: [*exits, up("o1", "octocat", "03:00")], posts: { KEY => posts } })
      assert_equal [0, "fake  forwarded 0; not forwarded: the adapter doesn't say what its posts read\n"], wf_poll
    end
    assert_empty answers

    # Whatever it left is closed as the step ends.
    answer
    assert_equal "Answered in wf.", closed_text
  end

  # -- too long --

  # The fake, but it can't show an item that offers choices.
  def short_of_room(result = '{"ref":"short","url":"u"}')
    adapter = File.join(@tmp, "wf-hook-small")
    File.write(adapter, <<~RUBY)
      #!/usr/bin/env -S ruby --disable-gems
      input = $stdin.read
      File.open(ENV["WF_HOOK_FAKE_LOG"], "a") { |f| f.puts input }
      if input.include?('"verb":"forward"')
        puts input.include?('"choices":[]') ? '#{result}' : '{"too_long":true}'
      elsif input.include?('"verb":"poll"')
        puts File.exist?(ENV["WF_HOOK_FAKE_SCRIPT"]) ? File.read(ENV["WF_HOOK_FAKE_SCRIPT"]) : '{"signals":[]}'
      else
        puts "{}"
      end
    RUBY
    File.chmod(0o755, adapter)
    config(adapter: adapter)
  end

  def test_a_step_too_long_goes_out_without_exits
    short_of_room
    waiting
    assert_equal [0, "fake  forwarded 1\n"], wf_poll
    assert_equal({ "kind" => "step", "key" => KEY, "project" => "alpha", "title" => "Deliver it, or send it back with changes?",
                   "body" => [{ "text" => "This is too long to show here, so it can't be answered here. Answer it in wf: " \
                                          "wf answer --run r-1@alpha approve|changes" }],
                   "choices" => [] }, requests("forward").last["item"])

    # Nothing said there answers it, not even under what looks like an exit.
    File.write(@env["WF_HOOK_FAKE_SCRIPT"], JSON.generate("signals" => [
      *exits, up("o1", "octocat", "03:00"), comment("c1", "octocat", "04:00", text: "approve"), up("c1", "octocat", "05:00")
    ]))
    wf_poll
    assert_equal [[], [], 2], [answers, notes, requests("forward").size]

    answer
    assert_equal "Answered in wf.", closed_text
  end

  # One that went out short at first isn't tried again in the same words.
  def test_a_step_wf_cannot_read_and_too_long_anyway_is_not_forwarded
    short_of_room('{"too_long":true}')
    ref, = shows(LONG)
    File.delete(store.blob_path(ref))
    assert_equal [0, "fake  forwarded 0; not forwarded: too long to show\n"], wf_poll
    assert_equal 1, requests("forward").size
  end

  def test_a_step_too_long_even_without_exits_is_not_forwarded
    short_of_room('{"too_long":true}')
    waiting
    assert_equal [0, "fake  forwarded 0; not forwarded: too long to show\n"], wf_poll
    assert_empty state.items
  end

  # -- an adapter written before steps --

  def test_an_adapter_of_version_1_still_gets_questions
    config(adapter: "#{FAKE}-v1")
    waiting
    assert_equal [0, "fake  forwarded 0; not forwarded: unknown protocol 2 (this adapter speaks 1)\n"], wf_poll

    agent_asks
    signals(comment("c1", "octocat", "01:00", text: "Tabs", key: "r-2:6@alpha"))
    store.hold_run("r-2") { wf_poll }
    assert_equal [%w[r-2:6@alpha], ["fake:r-2:6@alpha"]], [state.items.keys, state.items.values.map { |i| i["ref"] }]
    store.hold_run("r-2") { assert_equal 0, wf_poll.first }
    assert_equal 1, requests("poll").last["protocol"]
    assert_equal 1, store.events("r-2").count { |e| e["type"] == "question.answered" }
  end

  # An adapter that went back to version 1 with a step's item open: what it
  # can do goes on, and the hook says what it can't.
  def test_an_adapter_gone_back_to_version_1_still_answers_and_closes_questions
    waiting
    agent_asks
    store.hold_run("r-2") { wf_poll }
    config(adapter: "#{FAKE}-v1")
    signals(comment("c1", "octocat", "01:00", text: "Tabs", key: "r-2:6@alpha"))
    failing = [1, "fake  failing: unknown protocol 2 (this adapter speaks 1)\n"]
    store.hold_run("r-2") { assert_equal failing, wf_poll }
    assert_equal 1, store.events("r-2").count { |e| e["type"] == "question.answered" }
    assert_equal [["r-2:6@alpha", "Answered via fake (octocat): Tabs"]], outcomes
    assert_equal "unknown protocol 2 (this adapter speaks 1)", state.error

    # The step answered in wf, its item stays open until it can be closed.
    answer
    assert_equal failing, wf_poll
    refute item["closed_at"]
    config
    assert_equal [0, "fake  forwarded 0, closed 1\n"], wf_poll
  end

  # -- a locale that isn't UTF-8 (a service manager may set none) --

  def test_a_pass_reads_a_project_noted_under_a_name_that_is_not_ascii
    @env["LC_ALL"] = "C"
    note = -> { Wf::Projects.new(@env).note(Struct.new(:name, :state_root, :checkout).new("größe", store.root, "#{@tmp}/größe")) }
    waiting
    note.call
    out, err, st = store.hold_run("r-1") { Open3.capture3(@env, RbConfig.ruby, File.join(Wf::ROOT, "exe", "wf"), "hooks", "poll", unsetenv_others: true) }
    assert_equal ["fake  forwarded 1\n", "", 0], [out, err, st.exitstatus]
    assert_equal "r-1:9@größe", requests("forward").first["item"]["key"]
  end

  # -- end to end: acceptance/007's workflow, its owner away from the machine --

  def test_a_run_goes_on_after_a_thumbs_up_and_its_second_visit_gets_its_own_item
    dir = File.expand_path("../acceptance/007-owner-sends-it-back", __dir__)
    work = File.join(@tmp, "work")
    FileUtils.mkdir_p(work)
    @env["XDG_STATE_HOME"] = File.join(work, "state") # where the run's owner key is
    picks = %w[o2 o1]
    at = AcceptanceRun.new(dir, work, scripted_owner: false).call do |a|
      Wf::Projects.new(@env).note(Struct.new(:name, :state_root, :checkout).new("alpha", a.store.root, work))
      a.clock.on_tick do
        next unless Wf::Views.waiting_on_owner(a.store).any?

        open = state.tracked.keys.last
        signals(*(open ? [*exits(key: open), up(picks.shift, "octocat", "03:00", key: open)] : []))
        out = StringIO.new
        assert_equal 0, Wf::CLI.start(%w[hooks poll], env: @env, out: out, err: out, clock: Wf::FakeClock.new), out.string
      end
    end
    assert_equal [0, []], [at.rc, picks]
    reported = at.events.select { |e| e["type"] == "step.reported" && e["author"] == "owner" }
    assert_equal %w[changes approve], reported.map { |e| e["payload"]["exit"] }
    turns = at.events.select { |e| e["type"] == "turn.started" && e.dig("payload", "role") == "owner" }
    assert_equal turns.map { |e| "#{e["id"]}@alpha" }, requests("forward").map { |r| r["item"]["key"] }
    assert_equal ["Answered via fake (octocat): picked changes.", "Answered via fake (octocat): picked approve."], outcomes.map(&:last)
    assert_empty Wf::Signatures.project(at.events).anomalies
  end
end
