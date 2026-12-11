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

  # The draft: what a refused stale form held when Esc closed it.

  OFFER = "[ctrl-r bring back draft]"

  def footer(app, width: 100) = Wf::Tui::Frame.build(app, width: width, height: 20).last(4).join(" ")
  def assert_offered(app) = (assert_includes(footer(app), OFFER); app)
  def refute_offered(app) = (refute_includes(footer(app), OFFER); app)

  # An answer form refused as stale with text in it, closed, and the run
  # waiting on the owner again.
  def refused_answer(*typed)
    visit("approve", "Ship the first one?")
    a = keys(app.update(:enter), *typed)
    answered_elsewhere
    visit("approve", "Ship the second one?")
    refute_offered(submit(a))
  end

  def test_a_stale_forms_text_is_offered_back_and_brought_back_only_on_request
    live do
      again = polled(refused_answer("o", "k").update(:escape)).update(:enter)
      assert_equal "", assert_offered(again).text
      before = events.size
      back = refute_offered(again.update(:restore))
      assert_equal ["ok", before], [back.text, events.size]

      back = keys(back, :backspace, "!")
      assert_equal "answered r-1: approve", submit(back).notice
      assert_equal "o!", @local.blob(events.last.dig("payload", "text_ref"))
    end
  end

  def test_a_draft_not_brought_back_is_never_sent
    live do
      again = polled(refused_answer("o", "k").update(:escape)).update(:enter)
      submit(again.update("n"))
      assert_equal "n", @local.blob(events.last.dig("payload", "text_ref"))
    end
  end

  def test_the_draft_is_the_text_as_it_stood_at_esc
    live do
      a = refused_answer("o", "k").update("!")
      assert_equal "ok!", polled(a.update(:escape)).update(:enter).update(:restore).text
      cleared = keys(a, :backspace, :backspace, :backspace, :escape)
      refute_offered(polled(cleared).update(:enter))
    end
  end

  def test_the_exit_is_not_carried_over
    live do
      again = polled(refused_answer(:tab, "x").update(:escape)).update(:enter)
      assert_equal "approve", again.update(:restore).form.exit
    end
  end

  def test_a_draft_goes_under_what_is_already_typed
    live do
      again = polled(refused_answer("o", "k").update(:escape)).update(:enter)
      assert_equal "n\nok", keys(again, "n", :restore).text
    end
  end

  def test_esc_elsewhere_discards
    live do
      visit("approve", "Ship it?")
      again = keys(app.update(:enter), "x", :escape, :enter)
      refute_offered(again)
      assert_equal "", again.update(:restore).text
    end
  end

  # Brought back, it is text like any other.
  def test_esc_discards_a_draft_once_brought_back_but_not_before
    live do
      again = polled(refused_answer("o", "k").update(:escape)).update(:enter)
      again = assert_offered(keys(again, :escape, :enter))
      refute_offered(keys(again, :restore, :escape, :enter))
    end
  end

  # The step is still waiting on this form: Esc cancels it, as ever.
  def test_esc_after_another_refusal_discards
    visit("approve", "Ship it?")
    refused = submit(live { app.update(:enter).update("x") })
    assert_match(/nothing was recorded/, refused.form.message)
    refute_offered(keys(refused, :escape, :enter))
  end

  def test_a_draft_is_offered_only_on_its_own_run
    live do
      a = refused_answer("o", "k").update(:escape)
      other = Wf::Views::Inbox::Entry.new(kind: :waiting, run: "r-2", step: "approve", question: "q", exits: %w[approve],
                                          waiting: 1, bound_key_id: @key.key_id, read_only: false)
      refute_offered(a.update(App::Poll.new(entries: [other], now: @clock.now)).update(:enter))
    end
  end

  def test_a_replys_draft_is_offered_too_even_to_the_owners_step
    live do
      agent_turn
      ask("Tabs or spaces?")
      a = keys(app.update(:enter), "o", "k")
      replied_elsewhere
      visit("approve", "Ship it?")
      a = submit(a)
      assert_match(/no open question/, a.form.message)
      assert_equal "ok", assert_offered(polled(a.update(:escape)).update(:enter)).update(:restore).text
    end
  end

  # Answered, but not typed into the agent's tab yet.
  def test_and_when_the_question_was_only_just_answered
    live do
      agent_turn
      ask("Tabs or spaces?")
      a = keys(app.update(:enter), "o", "k")
      Wf::Actions::Reply.call(store: @local, run: "r-1", text: "remote", key: @key)
      a = submit(a).update(:escape)
      append("question.delivered", { "question" => events.last.dig("payload", "question") })
      ask("Drop the table?")
      assert_equal "ok", assert_offered(polled(a).update(:enter)).update(:restore).text
    end
  end

  def test_a_tap_brings_the_draft_back
    live do
      again = polled(refused_answer("o", "k").update(:escape)).update(:enter)
      row = Wf::Tui::Frame.build(again, width: 100, height: 20).index { |l| l.include?(OFFER) }
      col = Wf::Tui::Frame.build(again, width: 100, height: 20)[row].index(OFFER) + 2
      assert_equal :restore, Wf::Tui::Frame.tap(again, Wf::Tui::Input::Tap.new(row: row, col: col), width: 100, height: 20)
    end
  end
end
