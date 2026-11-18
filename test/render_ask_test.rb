# frozen_string_literal: true

require "test_helper"

# The turn prompt's wf ask line and the delivered answer (cycle ask-the-owner 01).
class RenderAskTest < Minitest::Test
  STEP = Wf::Step.new(name: "build", kind: :agent, by: "dev", prompt: "Implement it.", exits: %w[done blocked])
  ASK_LINE = 'To ask the owner something without ending this step, run:  wf ask "<question>"  ' \
             "(if you cannot go on without the answer, stop; it will arrive as your next message)"

  def test_the_turn_prompt_offers_wf_ask_only_when_an_owner_is_bound
    with = Wf::Render.turn(request: "r", step: STEP, owner: true)
    assert_includes with, ASK_LINE
    assert_operator with.index(ASK_LINE), :>, with.index("Run exactly one of these, then stop.")
    refute_includes Wf::Render.turn(request: "r", step: STEP), "wf ask"
  end

  def test_the_answer
    text = Wf::Render.answer(question: "Tabs or spaces?", answer: "Spaces.", step: STEP)
    assert_equal <<~TEXT, text
      ## The owner's answer
      You asked: Tabs or spaces?

      Spaces.

      Continue step "build".
      When you are done, run:  wf done "<one-paragraph summary>"
      If you cannot proceed, run:  wf blocked "<why>"
      Run exactly one of these, then stop.
      #{ASK_LINE}
    TEXT
  end
end
