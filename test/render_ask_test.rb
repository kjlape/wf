# frozen_string_literal: true

require "test_helper"

# The turn prompt's wf ask line and the delivered answer (cycle ask-the-owner 01).
class RenderAskTest < Minitest::Test
  STEP = Wf::Step.new(name: "build", kind: :agent, by: "dev", prompt: "Implement it.", exits: %w[done blocked])
  ASK_LINE = 'To ask the owner something without ending this step, run:  wf ask "<question>"  ' \
             "(it also works for a question you can keep working around). " \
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

  # daemon 14: an adopted agent's commands spell the run's environment.
  def test_every_command_names_the_wf_it_is_given
    wf = "env WF_RUN=r-1 /opt/wf"
    text = Wf::Render.answer(question: "q", answer: "a", step: STEP, wf: wf)
    assert_includes text, %(#{wf} done "<one-paragraph summary>")
    assert_includes text, %(#{wf} blocked "<why>")
    assert_includes text, %(run:  #{wf} ask "<question>")
  end
end
