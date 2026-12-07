# frozen_string_literal: true

require "test_helper"
require "wf/tui"

# The TUI's asked entries, reply form and the run view's question row
# (cycle ask-the-owner 02). Pure: the loop runs Actions::Reply.
class TuiReplyTest < Minitest::Test
  E = Wf::Views::Inbox::Entry
  V = Wf::Views::Run
  App = Wf::Tui::App
  NOW = Time.utc(2026, 11, 17, 12, 0, 0)

  def asked(run = "r-1", read_only: false)
    E.new(kind: :asked, run: run, step: "build", role: "dev", question: "Use tabs or spaces?\nOr both?",
          waiting: 180, bound_key_id: "k", read_only: read_only)
  end

  def app(*entries) = App.new(owner_key_id: "k", state_dir: "/s").update(App::Poll.new(entries: entries, now: NOW))
  def keys(app, *events) = events.reduce(app) { |a, e| a.update(e) }
  def frame(app, height: 12, width: 80) = Wf::Tui::Frame.build(app, width: width, height: height).map(&:rstrip)

  def test_an_asked_row
    assert_includes frame(app(asked)), "> asked    r-1  build  dev (3m)  Use tabs or spaces?…"
    assert_includes frame(app(asked(read_only: true))), "> asked    r-1  build  dev (3m)  [read-only]  Use tabs or spaces?…"
  end

  def test_enter_opens_the_reply_form_without_exits
    a = app(asked).update(:enter)
    assert_equal :form, a.mode
    assert_equal :reply, a.form.kind
    assert_equal [], a.form.exits
    assert_nil a.form.exit
    lines = frame(keys(a, "S", "p"))
    assert_equal "reply  r-1  build  dev", lines[2]
    assert_includes lines, "Use tabs or spaces?"
    assert_includes lines, "Or both?"
    assert_includes lines, "Sp_"
    refute(lines.any? { |l| l.start_with?("exit:") })
    assert_equal Wf::Tui::Frame::REPLY_HELP, lines.last
    assert_equal a.form, a.update(:tab).form
  end

  def test_submit_asks_for_a_reply_and_ok_says_replied
    a = keys(app(asked).update(:enter), "S", "p", :submit)
    assert_equal App::Submit.new(run: "r-1", exit: nil, text: "Sp", kind: :reply), a.submit
    ok = Wf::Actions::Reply::Ok.new(event: { "id" => "r-1:7" })
    a = a.update(App::Answered.new(ok))
    assert_equal [:inbox, "replied r-1"], [a.mode, a.notice]
  end

  def test_a_rejection_stays_on_the_form
    a = keys(app(asked).update(:enter), "x", :submit)
    a = a.update(App::Answered.new(Wf::Actions::Reply::Rejected.new(67, "wf: run r-1 has no open question.")))
    assert_equal :form, a.mode
    assert_equal "wf: run r-1 has no open question.", a.form.message
  end

  def test_a_read_only_entry_says_why
    a = app(asked(read_only: true)).update(:enter)
    assert_equal :inbox, a.mode
    assert_equal "r-1 is read-only here: it is bound to key k, not yours", a.notice
  end

  def test_the_loop_submits_a_reply_through_actions_reply
    calls = []
    fake = Module.new do
      define_singleton_method(:call) do |**kw|
        calls << kw
        Wf::Actions::Reply::Ok.new(event: {})
      end
    end
    submit = App::Submit.new(run: "r-1", exit: nil, text: "Sp", kind: :reply)
    result = Wf::Tui.submit(:store, submit, :key, reply: fake)
    assert_instance_of Wf::Actions::Reply::Ok, result
    assert_equal [{ store: :store, run: "r-1", text: "Sp", key: :key }], calls
  end

  # The run view: the question under the step row it was asked in.
  def view(status: :answered, options: [])
    q = V::Question.new(step: "build", role: "dev", text: "Use tabs or spaces?\nOr both?",
                        answer: status == :open ? nil : "Spaces.", status: status, seq: 9, options: options)
    V::View.new(header: V::Header.new(run: "r-1", workflow: "fix", state: :running, step: "build", turns: 1),
                steps: [V::Step.new(step: "build", by: "dev", trigger: "start", outcome: "open", duration: 60)],
                sessions: [], anomalies: [], tail: [], question: q)
  end

  def polled(a, v) = a.update(App::Poll.new(entries: a.entries, now: NOW, view: v))

  def test_the_question_row_and_its_pager
    a = polled(app(asked).update("v"), view)
    lines = frame(a, height: 20)
    i = lines.index { |l| l.include?("build  dev  start  open") }
    assert_equal "    asked: Use tabs or spaces?…  answered", lines[i + 1]
    a = keys(a, :down, :down)
    assert_equal 1, a.row
    assert_equal ">   asked: Use tabs or spaces?…  answered", frame(a, height: 20)[i + 1]
    a = a.update(:enter)
    assert_equal :pager, a.mode
    assert_equal "r-1  build  question", a.pager.title
    assert_equal "dev asked (#9):\nUse tabs or spaces?\nOr both?\n\nThe owner's answer:\nSpaces.\n", a.pager.text
  end

  def test_the_options_under_the_question_row_and_in_its_pager
    options = [{ label: "Spaces", description: "matches the repo" }, { label: "Tabs", description: nil }]
    a = polled(app(asked).update("v"), view(options: options))
    lines = frame(a, height: 20)
    i = lines.index { |l| l.include?("build  dev  start  open") }
    assert_equal ["    asked: Use tabs or spaces?…  answered", "      1. Spaces — matches the repo", "      2. Tabs"],
                 lines[i + 1, 3]
    a = keys(a, :down, :down, :down)
    assert_equal 1, a.row, "the options are not rows of their own"
    a = a.update(:enter)
    assert_equal "dev asked (#9):\nUse tabs or spaces?\nOr both?\n  1. Spaces — matches the repo\n  2. Tabs\n\n" \
                 "The owner's answer:\nSpaces.\n", a.pager.text
  end

  def test_a_from_the_run_view_of_an_asked_run_opens_the_reply_form
    a = polled(app(asked).update("v"), view(status: :open)).update("a")
    assert_equal [:form, :reply, :run], [a.mode, a.form.kind, a.form.from]
  end
end
