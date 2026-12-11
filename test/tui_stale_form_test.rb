# frozen_string_literal: true

require "test_helper"
require "wf/tui"

# The TUI's form answers only what the owner was shown when it opened: once
# that visit to the step, or that question, has been answered elsewhere, a
# submit is refused, though the run be waiting on the owner again.
class TuiStaleFormTest < Minitest::Test
  App = Wf::Tui::App

  def setup
    @tmp = File.realpath(Dir.mktmpdir("wf-tui-stale-form"))
    @key = Wf::OwnerKey.init!(File.join(@tmp, "owner"))
    @clock = Wf::FakeClock.new
    @local = @store = Wf::Store.new(File.join(@tmp, ".wf"), clock: @clock)
    append("workflow.bound", { "workflow" => "fix", "digest" => "d" })
    append("run.started", { "cause" => "start" })
    append("principal.bound", { "role" => "owner", "key_id" => @key.key_id, "public_key" => @key.public_key })
  end

  def teardown = FileUtils.rm_rf(@tmp)

  def append(type, payload, author: "runner") = @local.append("r-1", type: type, author: author, payload: payload)
  def events = @local.events("r-1")

  def visit(step, prompt, exits: %w[approve changes])
    append("step.entered", { "from" => nil, "to" => step, "trigger" => "start", "turn" => 0, "exits" => exits })
    append("turn.started", { "role" => "owner", "turn" => 1, "prompt_ref" => @local.put_blob(prompt) })
  end

  # Someone answers the open visit elsewhere, and the run goes on.
  def answered_elsewhere
    assert_instance_of Wf::Actions::Answer::Ok,
                       Wf::Actions::Answer.call(store: @local, run: "r-1", exit: "changes", text: "remote", key: @key)
    append("turn.ended", { "role" => "owner", "turn" => 1, "outcome" => "reported" })
  end

  def agent_turn
    append("step.entered", { "from" => nil, "to" => "build", "trigger" => "start", "turn" => 0, "script" => false })
    append("turn.started", { "role" => "dev", "turn" => 1 })
  end

  def ask(text, options: nil)
    append("question.asked", { "step" => "build", "turn" => 1, "text_ref" => @local.put_blob(text), "options" => options }.compact,
           author: "agent:r-1/dev")
  end

  def replied_elsewhere
    result = Wf::Actions::Reply.call(store: @local, run: "r-1", text: "remote", key: @key)
    assert_instance_of Wf::Actions::Reply::Ok, result
    append("question.delivered", { "question" => result.event.dig("payload", "question") })
  end

  def live(&) = @local.hold_run("r-1", &)
  def app = App.new(owner_key_id: @key.key_id, state_dir: @store.root).then { |a| polled(a) }
  def polled(app) = app.update(Wf::Tui.poll(@store, @key.key_id, @clock.now, app))
  def keys(app, *events) = events.reduce(app) { |a, e| a.update(e) }

  # ctrl-s, and what the loop makes of it.
  def submit(app)
    app = app.update(:submit)
    app.update(App::Answered.new(Wf::Tui.submit(@store, app.submit, @key)))
  end

  # The form stays open, saying why, with what was typed.
  def assert_refused(app, message, text:)
    before = events.size
    app = submit(app)
    assert_equal before, events.size, "nothing is recorded"
    assert_equal [:form, "#{message}\nwf: nothing was recorded.", text], [app.mode, app.form&.message, app.text]
    frame = Wf::Tui::Frame.build(app, width: 100, height: 20).map(&:rstrip)
    assert_includes frame, message
    assert_includes frame, "#{text}_"
    app
  end

  GONE = "wf: step approve is no longer waiting for that answer in run r-1."

  def test_a_form_left_open_does_not_answer_the_steps_next_visit
    live do
      visit("approve", "Ship the first one?")
      a = keys(app.update(:enter), "o", "k")
      answered_elsewhere
      visit("approve", "Ship the second one?")
      refused = assert_refused(polled(a), GONE, text: "ok")
      assert_refused(refused, GONE, text: "ok")

      again = polled(refused.update(:escape)).update(:enter)
      assert_equal "Ship the second one?", again.form.question
      assert_equal [:inbox, "answered r-1: approve"], submit(again).then { |x| [x.mode, x.notice] }
    end
  end

  def test_nor_another_step_with_an_exit_of_that_name
    live do
      visit("approve", "Ship it?")
      a = app.update(:enter).update("x")
      answered_elsewhere
      visit("release", "Release it?")
      assert_refused(a, GONE, text: "x")
    end
  end

  def test_nor_one_opened_from_the_run_view_or_read_in_the_pager
    live do
      visit("approve", "Ship it?")
      a = polled(app.update("v")).update("a").update("x")
      answered_elsewhere
      visit("approve", "Ship it now?")
      a = polled(polled(a).update(:open)).update(:escape)
      assert_equal :run, assert_refused(a, GONE, text: "x").update(:escape).mode
    end
  end

  def test_nor_in_another_projects_root
    live do
      visit("approve", "Ship it?")
      here = Wf::Stores::Root.new(name: "here", store: Wf::Store.new(File.join(@tmp, "here"), clock: @clock), home: true)
      there = Wf::Stores::Root.new(name: "there", store: @local, home: false)
      @store = Wf::Stores.new([here, there])
      a = app.update(:enter)
      assert_equal "r-1@there", a.form.run
      answered_elsewhere
      visit("approve", "Ship it now?")
      refused = assert_refused(a, GONE, text: "")
      assert_equal "answered r-1@there: approve", submit(polled(refused.update(:escape)).update(:enter)).notice
    end
  end

  def test_a_reply_form_left_open_does_not_answer_the_next_question
    live do
      agent_turn
      first = ask("Tabs or spaces?")
      a = keys(app.update(:enter), "o", "k")
      replied_elsewhere
      ask("Drop the table?")
      refused = assert_refused(polled(a), "wf: question #{first["id"]} is no longer open in run r-1.", text: "ok")
      again = polled(refused.update(:escape)).update(:enter)
      assert_equal "Drop the table?", again.form.question
      assert_equal "replied r-1", submit(again.update("n")).notice
    end
  end

  # ctrl-s alone answers with the first option.
  def test_nor_does_a_pick
    options = [{ "label" => "Yes", "description" => nil }, { "label" => "No", "description" => nil }]
    live do
      agent_turn
      first = ask("Run the tests?", options: options)
      a = app.update(:enter)
      replied_elsewhere
      ask("Drop the table?", options: options)
      refused = assert_refused(a, "wf: question #{first["id"]} is no longer open in run r-1.", text: "")
      assert_equal "replied r-1", submit(polled(refused.update(:escape)).update(:enter)).notice
      assert_equal "Yes", events.last.dig("payload", "pick")
    end
  end
end
