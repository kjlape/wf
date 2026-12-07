# frozen_string_literal: true

require "test_helper"
require "support/acceptance"

# The runner waits on an open question and types the owner's answer into the
# agent's tab once it is idle (cycle ask-the-owner 01).
class AskRunnerTest < Minitest::Test
  include WfTestHelpers
  include PlayScript

  OWNED = <<~RUBY
    agent :dev, launch: "claude"
    human :owner

    workflow :fix do
      step :build, by: :dev, prompt: "Implement the request."
    end
  RUBY

  TWO_STEPS = <<~RUBY
    agent :dev, launch: "claude"
    agent :reviewer, launch: "claude"
    human :owner

    workflow :fix do
      step :build, by: :dev, prompt: "Implement the request."
      step :review, by: :reviewer, prompt: "Review it."
    end
  RUBY

  def ask(text = "Tabs or spaces?") = { "ask" => { "text" => text } }
  def done(text = "ok") = { "post" => { "exit" => "done", "text" => text } }
  def reply(text = "Spaces.") = { "reply" => { "text" => text } }

  def seq_of(events, type, &pick)
    i = events.index { |e| e["type"] == type && (!pick || pick.call(e)) } or flunk("no #{type}")
    i + 1
  end

  def test_ask_idle_reply_typed_in_then_done
    play({ "on_prompt" => [turn_with(ask), turn_with(done("Used spaces."))],
           "owner" => { "on_question" => [[reply]] } }, workflow: OWNED) do |at, events|
      assert_equal 0, at.rc
      t = types(events)
      assert_equal 1, t.count("turn.started")
      refute(events.any? { |e| e.dig("payload", "outcome") == "no_result" })
      assert_equal %w[question.asked question.answered question.delivered], t.grep(/\Aquestion\./)
      assert_equal "reported", events.find { |e| e["type"] == "turn.ended" }["payload"]["outcome"]
      assert_includes at.adapter.prompts.last[:text], "Spaces."
      assert_includes at.adapter.prompts.last[:text], "You asked: Tabs or spaces?"
      assert_includes at.adapter.prompts.first[:text], "wf ask"
      assert_equal [0], at.adapter.ask_results
      assert_equal [0], at.owner.reply_results
      assert_equal 0, at.adapter.unplayed
      assert_empty at.normalized_projection["anomalies"]
    end
  end

  def test_a_plain_reply_to_a_question_with_options_is_typed_in_as_none_of_them
    options = ["Spaces: matches the repo", "Tabs"]
    play({ "on_prompt" => [turn_with({ "ask" => { "text" => "Tabs or spaces?", "options" => options } }), turn_with(done)],
           "owner" => { "on_question" => [[reply]] } }, workflow: OWNED) do |at, events|
      assert_equal 0, at.rc
      assert_equal [0], at.adapter.ask_results
      asked = events.find { |e| e["type"] == "question.asked" }["payload"]
      assert_equal [{ "label" => "Spaces", "description" => "matches the repo" }, { "label" => "Tabs", "description" => nil }],
                   asked["options"]
      text = at.adapter.prompts.last[:text]
      assert_includes text, "picked: other\nThe owner chose none of your options. Their answer: Spaces.\n" \
                            "Reconsider how you framed the question before you carry on; " \
                            "if you still need a decision, ask again with "
      assert_empty at.normalized_projection["anomalies"]
    end
  end

  # Cycle structured-questions 02: the owner picks option 2 with a note.
  def test_a_pick_is_typed_in_naming_the_option_and_the_note
    options = ["Spaces: matches the repo", "Tabs: matches .editorconfig"]
    play({ "on_prompt" => [turn_with({ "ask" => { "text" => "Tabs or spaces?", "options" => options } }), turn_with(done)],
           "owner" => { "on_question" => [[{ "reply" => { "pick" => 2, "text" => "and fix .editorconfig" } }]] } },
         workflow: OWNED) do |at, events|
      assert_equal 0, at.rc
      assert_equal [0], at.owner.reply_results
      assert_equal "Tabs", events.find { |e| e["type"] == "question.answered" }["payload"]["pick"]
      text = at.adapter.prompts.last[:text]
      assert_includes text, "picked: Tabs\nThe owner picked option 2: Tabs (matches .editorconfig).\n" \
                            "Their note: and fix .editorconfig\n"
      assert_empty at.normalized_projection["anomalies"]
    end
  end

  def test_ask_keep_working_report_first_closes_the_question
    play({ "roles" => { "dev" => { "on_prompt" => [[{ "status" => "busy" }, ask, done, { "status" => "idle" }]] },
                        "reviewer" => { "on_prompt" => [turn_with({ "wait" => 6 }, done("fine"))] } },
           "owner" => { "on_question" => [[{ "wait" => 8 }, reply]] } }, workflow: TWO_STEPS) do |at, events|
      assert_equal 0, at.rc
      refute_includes types(events), "question.answered"
      refute_includes types(events), "question.delivered"
      assert_equal [67], at.owner.reply_results
      assert_equal 0, at.owner.unplayed
    end
  end

  def test_the_closed_reply_says_which_step_it_was_asked_in
    play({ "roles" => { "dev" => { "on_prompt" => [[{ "status" => "busy" }, ask, done, { "status" => "idle" }]] },
                        "reviewer" => { "on_prompt" => [turn_with({ "wait" => 6 }, done("fine"))] } } },
         workflow: TWO_STEPS) do |at, _|
      result = Wf::Actions::Reply.call(store: at.store, run: AcceptanceRun::RUN, text: "late", key: at.owner_key)
      assert_equal 67, result.code
      assert_includes result.message, "has no open question (it was asked in step build, which has ended)."
    end
  end

  def test_an_answer_while_busy_waits_for_idle
    play({ "on_prompt" => [[{ "status" => "busy" }, ask, { "wait" => 5 }, { "status" => "idle" }], turn_with(done)],
           "owner" => { "on_question" => [[reply]] } }, workflow: OWNED) do |at, events|
      assert_equal 0, at.rc
      answered = seq_of(events, "question.answered")
      delivered = seq_of(events, "question.delivered")
      idle = events.each_index.find { |i| i + 1 > answered && events[i]["type"] == "agent.signaled" &&
                                           events[i]["payload"]["signal"] == "idle" } + 1
      assert_operator answered, :<, idle
      assert_operator idle, :<, delivered
      assert_equal 2, at.adapter.prompts.size
    end
  end

  def test_without_status_the_turn_timeout_waits_for_the_question
    wf = OWNED.sub("workflow :fix do\n", "workflow :fix do\n  limits turn_timeout: 10, no_result_retries: 0\n")
    play({ "capabilities" => [], "status_after_launch" => "unknown",
           "on_prompt" => [[ask], [{ "wait" => 3 }, done("Used spaces.")]],
           "owner" => { "on_question" => [[{ "wait" => 30 }, reply]] } }, workflow: wf) do |at, events|
      assert_equal 0, at.rc, types(events).inspect
      assert_includes types(events), "question.delivered"
      assert_equal "reported", events.find { |e| e["type"] == "turn.ended" }["payload"]["outcome"]
    end
  end

  def test_without_status_the_timeout_restarts_at_delivery
    wf = OWNED.sub("workflow :fix do\n", "workflow :fix do\n  limits turn_timeout: 10, no_result_retries: 0\n")
    play({ "capabilities" => [], "status_after_launch" => "unknown",
           "on_prompt" => [[ask], [{ "wait" => 50 }]],
           "owner" => { "on_question" => [[{ "wait" => 30 }, reply]] } }, workflow: wf) do |at, events|
      assert_equal 1, at.rc
      delivered = seq_of(events, "question.delivered")
      ended = seq_of(events, "turn.ended")
      assert_operator delivered, :<, ended
      assert_equal "no_result", events[ended - 1]["payload"]["outcome"]
      # unplayed waits are left on the tab; the run ended
    end
  end

  def test_an_idle_edge_after_delivery_without_a_report_is_no_result
    wf = OWNED.sub("workflow :fix do\n", "workflow :fix do\n  limits no_result_retries: 0\n")
    play({ "on_prompt" => [turn_with(ask), turn_with], "owner" => { "on_question" => [[reply]] } }, workflow: wf) do |at, events|
      assert_equal 1, at.rc
      assert_equal "no_result", events.last["payload"]["reason"]
      assert_includes types(events), "question.delivered"
    end
  end
end
