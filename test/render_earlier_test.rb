# frozen_string_literal: true

require "test_helper"

# The turn prompt's ## Earlier steps section (cycle prompt-shaping 01).
class RenderEarlierTest < Minitest::Test
  STEP = Wf::Step.new(name: "build", kind: :agent, by: "dev", prompt: "Implement it.", exits: %w[done blocked])
  EARLIER = [{ step: "review", exit: "changes", text: "Name it better.", path: "/b/1" }].freeze

  def test_a_fresh_session_gets_the_section_as_before
    prompt = Wf::Render.turn(request: "r", step: STEP, earlier: EARLIER, base: "abc")
    assert_equal Wf::Render.turn(request: "r", step: STEP, earlier: EARLIER, base: "abc", fresh: true), prompt
    assert_includes prompt, <<~TEXT
      ## Earlier steps
      The run started from commit abc ($WF_BASE); `git diff $WF_BASE` shows the run's changes so far.

      ### review (changes)
      Name it better.
    TEXT
  end

  def test_a_reused_session_is_told_it_gets_only_what_is_new
    prompt = Wf::Render.turn(request: "r", step: STEP, earlier: EARLIER, base: "abc", fresh: false)
    assert_includes prompt, <<~TEXT
      ## Earlier steps (new since your last turn)
      Results you were shown before are not repeated; wf show $WF_RUN lists them all.

      ### review (changes)
      Name it better.
    TEXT
    refute_includes prompt, "$WF_BASE", "the tab already has the base"
  end

  def test_nothing_new_leaves_the_section_out
    refute_includes Wf::Render.turn(request: "r", step: STEP, earlier: [], fresh: false), "Earlier steps"
  end
end
