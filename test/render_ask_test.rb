# frozen_string_literal: true

require "test_helper"

# The turn prompt's wf ask line and the delivered answer (cycle ask-the-owner 01).
class RenderAskTest < Minitest::Test
  STEP = Wf::Step.new(name: "build", kind: :agent, by: "dev", prompt: "Implement it.", exits: %w[done blocked])
  ASK_LINE = 'To ask the owner something without ending this step, run:  wf ask "<question>"  ' \
             "(it also works for a question you can keep working around). " \
             'Offer choices with --option "<label>: <why>" (2 to 4; your recommendation first, and say so); ' \
             "the owner can always answer outside them. " \
             "If something only the owner can fix stops you (a locked signing key, a login, a permission prompt, " \
             "a missing secret), run wf ask with what you need and stop; the owner's reply arrives as your next " \
             "message, then carry on."
  BLOCKED_WITH_OWNER = 'If the step cannot be done at all, even with the owner\'s help, run:  wf blocked "<why>"'
  BLOCKED_ALONE = 'If you cannot proceed, run:  wf blocked "<why>"'

  def test_the_turn_prompt_offers_wf_ask_only_when_an_owner_is_bound
    with = Wf::Render.turn(request: "r", step: STEP, owner: true)
    assert_includes with, ASK_LINE
    assert_operator with.index(ASK_LINE), :>, with.index("Run exactly one of these, then stop.")
    refute_includes Wf::Render.turn(request: "r", step: STEP), "wf ask"
  end

  def test_with_an_owner_wf_blocked_is_only_for_a_step_that_cannot_be_done_at_all
    with = Wf::Render.turn(request: "r", step: STEP, owner: true)
    assert_includes with, BLOCKED_WITH_OWNER
    refute_includes with, BLOCKED_ALONE
  end

  def test_without_an_owner_the_blocked_line_stays
    without = Wf::Render.turn(request: "r", step: STEP)
    assert_includes without, BLOCKED_ALONE
    refute_includes without, "owner"
  end

  def test_the_answer
    text = Wf::Render.answer(question: "Tabs or spaces?", answer: "Spaces.", step: STEP)
    assert_equal <<~TEXT, text
      ## The owner's answer
      You asked: Tabs or spaces?

      Spaces.

      Continue step "build".
      When you are done, run:  wf done "<one-paragraph summary>"
      #{BLOCKED_WITH_OWNER}
      Run exactly one of these, then stop.
      #{ASK_LINE}
    TEXT
  end

  # Review: the escaped command is text, not a String#sub replacement, so a
  # state directory holding a quote or a backslash reaches the agent intact.
  def test_a_quote_or_backslash_in_the_wf_command_is_kept
    wf = "env WF_STATE_DIR=#{Shellwords.escape("/s/o'b\\c&d")} WF_RUN=r-1 /opt/wf"
    text = Wf::Render.answer(question: "q", answer: "a", step: STEP, wf: wf)
    assert_includes text, %(run:  #{wf} ask "<question>")
    earlier = [{ step: "plan", exit: "done", text: "planned", path: "/p" }]
    prompt = Wf::Render.turn(request: "r", step: STEP, earlier: earlier, fresh: false, wf: wf, run: "r-1", owner: true)
    assert_includes prompt, "#{wf} show r-1 lists them all."
    assert_includes prompt, %(run:  #{wf} ask "<question>")
  end

  # daemon 14: an adopted agent's commands spell the run's environment.
  def test_every_command_names_the_wf_it_is_given
    wf = "env WF_RUN=r-1 /opt/wf"
    text = Wf::Render.answer(question: "q", answer: "a", step: STEP, wf: wf)
    assert_includes text, %(#{wf} done "<one-paragraph summary>")
    assert_includes text, %(#{wf} blocked "<why>")
    assert_includes text, %(run:  #{wf} ask "<question>")
  end

  OPTIONS = [{ label: "Spaces", description: "matches the repo" }, { label: "Tabs", description: nil }].freeze

  # Cycle structured-questions 02, owner decision 13.
  def test_a_pick_with_a_note
    text = Wf::Render.answer(question: "Tabs or spaces?", answer: "and fix .editorconfig\n", step: STEP,
                             options: OPTIONS, pick: "Spaces")
    assert_equal <<~TEXT, text
      ## The owner's answer
      You asked: Tabs or spaces?

      picked: Spaces
      The owner picked option 1: Spaces (matches the repo).
      Their note: and fix .editorconfig

      Continue step "build".
      When you are done, run:  wf done "<one-paragraph summary>"
      #{BLOCKED_WITH_OWNER}
      Run exactly one of these, then stop.
      #{ASK_LINE}
    TEXT
  end

  def test_a_pick_without_a_note_or_a_description
    text = Wf::Render.answer(question: "Tabs or spaces?", answer: " ", step: STEP, options: OPTIONS, pick: "Tabs")
    assert_includes text, "You asked: Tabs or spaces?\n\npicked: Tabs\nThe owner picked option 2: Tabs.\n\nContinue"
    refute_includes text, "Their note"
  end

  # Cycle structured-questions 03, owner decisions 14 and 15.
  def test_a_plain_answer_to_a_question_with_options_is_none_of_them
    text = Wf::Render.answer(question: "Tabs or spaces?", answer: "Neither: this file is generated\n", step: STEP,
                             options: OPTIONS)
    assert_equal <<~TEXT, text
      ## The owner's answer
      You asked: Tabs or spaces?

      picked: other
      The owner chose none of your options. Their answer: Neither: this file is generated
      Reconsider how you framed the question before you carry on; if you still need a decision, ask again with wf ask.

      Continue step "build".
      When you are done, run:  wf done "<one-paragraph summary>"
      #{BLOCKED_WITH_OWNER}
      Run exactly one of these, then stop.
      #{ASK_LINE}
    TEXT
  end

  def test_none_of_them_names_the_agents_wf
    wf = "env WF_RUN=r-1 /opt/wf"
    text = Wf::Render.answer(question: "q", answer: "Neither.", step: STEP, wf: wf, options: OPTIONS)
    assert_includes text, "ask again with #{wf} ask.\n"
  end

  def test_a_question_without_options_is_delivered_as_before
    assert_equal Wf::Render.answer(question: "q", answer: "Spaces.", step: STEP),
                 Wf::Render.answer(question: "q", answer: "Spaces.", step: STEP, options: [])
    refute_includes Wf::Render.answer(question: "q", answer: "Spaces.", step: STEP), "picked:"
  end

  def test_the_turn_prompt_tells_agents_to_offer_options
    wf = "env WF_RUN=r-1 /opt/wf"
    prompt = Wf::Render.turn(request: "r", step: STEP, owner: true, wf: wf)
    assert_includes prompt, 'Offer choices with --option "<label>: <why>" (2 to 4; your recommendation first, and say so); ' \
                            "the owner can always answer outside them."
    assert_includes prompt, %(run:  #{wf} ask "<question>")
  end
end
