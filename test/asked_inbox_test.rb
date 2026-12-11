# frozen_string_literal: true

require "test_helper"

# Views.asked_of_owner and the inbox's asked entries (cycle ask-the-owner 02).
class AskedInboxTest < Minitest::Test
  def setup
    @tmp = File.realpath(Dir.mktmpdir("wf-asked-inbox"))
    @env = { "WF_STATE_DIR" => File.join(@tmp, ".wf"), "XDG_STATE_HOME" => File.join(@tmp, "state") }
    @key = Wf::OwnerKey.init!(Wf::OwnerKey.dir(@env))
    @clock = Wf::FakeClock.new
    @store = Wf::Store.new(@env["WF_STATE_DIR"], clock: @clock)
  end

  def teardown = FileUtils.rm_rf(@tmp)

  def append(run, type, payload, author: "runner") = @store.append(run, type: type, author: author, payload: payload)

  def asked(run, question: "Use tabs or spaces?\nOr both?", key_id: @key.key_id, step: "build", options: nil)
    append(run, "workflow.bound", { "workflow" => "fix", "digest" => "d" })
    append(run, "run.started", { "cause" => "start" })
    append(run, "principal.bound", { "role" => "owner", "key_id" => key_id, "public_key" => @key.public_key })
    append(run, "step.entered", { "from" => nil, "to" => step, "trigger" => "start", "turn" => 0, "script" => false })
    append(run, "turn.started", { "role" => "dev", "turn" => 1 })
    payload = { "step" => step, "turn" => 1, "text_ref" => @store.put_blob(question) }
    payload["options"] = options if options
    append(run, "question.asked", payload, author: "agent:#{run}/dev")
  end

  def holding(runs, &block)
    return block.call if runs.empty?

    @store.hold_run(runs.first) { holding(runs.drop(1), &block) }
  end

  def asked_of_owner(live: ["r-1"]) = holding(live) { Wf::Views.asked_of_owner(@store) }

  def inbox(live: ["r-1"], key_id: @key.key_id)
    holding(live) { Wf::Views::Inbox.build(@store, owner_key_id: key_id, now: @clock.now) }
  end

  def reply(run)
    @store.hold_run(run) { Wf::Actions::Reply.call(store: @store, run: run, text: "Spaces.", key: @key) }
  end

  def test_one_live_run_with_an_open_question
    asked("r-1")
    a, = asked_of_owner
    assert_equal ["r-1", "build", "dev", "Use tabs or spaces?\nOr both?", @key.key_id, 6],
                 [a.run, a.step, a.role, a.question, a.bound_key_id, a.seq]
    assert_equal @store.events("r-1").last["ts"], a.asked_at
  end

  def test_answered_not_delivered_is_not_listed
    asked("r-1")
    reply("r-1")
    assert_equal [], asked_of_owner
  end

  def test_a_dead_run_is_not_listed
    asked("r-1")
    assert_equal [], asked_of_owner(live: [])
  end

  def test_two_runs_newest_first
    asked("r-a")
    @clock.sleep(60)
    asked("r-b")
    assert_equal %w[r-b r-a], asked_of_owner(live: %w[r-a r-b]).map(&:run)
  end

  def test_the_inbox_entry_and_its_lines
    asked("r-1")
    @clock.sleep(180)
    e, = inbox
    assert_equal [:asked, "r-1", "build", "dev", 180, false], [e.kind, e.run, e.step, e.role, e.waiting, e.read_only]
    assert_equal <<~TEXT, Wf::Views::Inbox.render([e], owner_key_id: @key.key_id, now: @clock.now)
      asked    r-1  build  dev (3m)  Use tabs or spaces?…
               reply: wf reply --run r-1 "<text>"
    TEXT
  end

  OPTIONS = [{ "label" => "Spaces", "description" => "matches the rest of the repo" },
             { "label" => "Tabs", "description" => nil }].freeze

  def test_options_are_numbered_under_the_question
    asked("r-1", question: "Tabs or spaces for the config file?", options: OPTIONS)
    @clock.sleep(240)
    a, = asked_of_owner
    assert_equal [{ label: "Spaces", description: "matches the rest of the repo" }, { label: "Tabs", description: nil }],
                 a.options
    e, = inbox
    assert_equal a.options, e.options
    assert_equal <<~TEXT, Wf::Views::Inbox.render([e], owner_key_id: @key.key_id, now: @clock.now)
      asked    r-1  build  dev (4m)  Tabs or spaces for the config file?
                 1. Spaces — matches the rest of the repo
                 2. Tabs
               reply: wf reply --run r-1 --pick <n> ["<note>"]
                  or: wf reply --run r-1 "<text>"
    TEXT
  end

  def test_a_question_without_options_has_none
    asked("r-1")
    assert_equal [], asked_of_owner.first.options
    assert_equal [], inbox.first.options
  end

  def test_read_only_with_another_key_or_none
    other = Wf::OwnerKey.init!(File.join(@tmp, "other"))
    asked("r-1", key_id: other.key_id)
    e, = inbox
    assert e.read_only
    assert_includes Wf::Views::Inbox.render([e], owner_key_id: @key.key_id, now: @clock.now),
                    "read-only: bound to owner key #{other.key_id}, not yours (#{@key.key_id})"
    e, = inbox(key_id: nil)
    assert e.read_only
    assert_includes Wf::Views::Inbox.render([e], owner_key_id: nil, now: @clock.now), "you have no owner key"
  end

  def test_wf_inbox_exits_1
    asked("r-1")
    out = StringIO.new
    code = @store.hold_run("r-1") { Wf::CLI.start(["inbox"], env: @env, cwd: @tmp, out: out, err: StringIO.new, clock: @clock) }
    assert_equal 1, code
    assert_includes out.string, "asked    r-1  build  dev"
  end

  def test_an_asked_run_the_daemon_does_not_hold_is_in_a_terminal
    asked("r-1")
    @clock.sleep(180)
    e, = holding(["r-1"]) { Wf::Views::Inbox.build(@store, owner_key_id: @key.key_id, now: @clock.now, held: Set.new) }
    assert_equal [:asked, true], [e.kind, e.terminal]
    assert_equal "asked    r-1  build  dev (3m)  [in a terminal]  Use tabs or spaces?…\n",
                 Wf::Views::Inbox.render([e], owner_key_id: @key.key_id, now: @clock.now).lines.first
    e, = holding(["r-1"]) do
      Wf::Views::Inbox.build(@store, owner_key_id: @key.key_id, now: @clock.now, held: Set[[@store.root, "r-1"]])
    end
    assert_equal [:asked, false], [e.kind, e.terminal]
  end

  def test_a_question_with_options_in_a_terminal_keeps_its_tag_on_the_question
    asked("r-1", options: OPTIONS)
    e, = holding(["r-1"]) { Wf::Views::Inbox.build(@store, owner_key_id: @key.key_id, now: @clock.now, held: Set.new) }
    lines = Wf::Views::Inbox.render([e], owner_key_id: @key.key_id, now: @clock.now).lines.first(3)
    assert_match(/\Aasked    r-1  build  dev \(\d+s\)  \[in a terminal\]  Use tabs/, lines[0])
    assert_equal ["           1. Spaces — matches the rest of the repo\n", "           2. Tabs\n"], lines[1, 2]
  end

  def test_wf_inbox_prints_the_options
    asked("r-1", options: OPTIONS)
    out = StringIO.new
    @store.hold_run("r-1") { Wf::CLI.start(["inbox"], env: @env, cwd: @tmp, out: out, err: StringIO.new, clock: @clock) }
    assert_includes out.string, "\n           1. Spaces — matches the rest of the repo\n           2. Tabs\n"
  end
end
