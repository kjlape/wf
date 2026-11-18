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

  # Cycle prompt-shaping 02 (decision B1): a long result is an opening and a
  # path to read, never a silent cut.
  def long(text) = [{ step: "review_5", exit: "approve", text: text, path: "/state/blobs/ab" }]

  def test_a_long_result_shows_its_first_lines_and_says_to_read_the_file
    # The opening 20 lines fit in 1,000 characters; the rest are longer.
    widths = [40] * 20 + [66] * 9 + [65] * 11
    lines = widths.each_with_index.map { |w, i| "line #{i + 1} ".ljust(w, "x") }
    text = lines.join("\n")
    assert_equal 2148, text.length
    prompt = Wf::Render.turn(request: "r", step: STEP, earlier: long(text))
    assert_includes prompt, "### review_5 (approve, 2148 characters; read the file)\n#{lines.first(20).join("\n")}\n" \
                            "[wf: 2148 characters in all; read the whole result: /state/blobs/ab]\n"
    (21..40).each { |i| refute_includes prompt, "line #{i} " }
  end

  def test_a_long_result_on_one_line_shows_its_first_thousand_characters
    prompt = Wf::Render.turn(request: "r", step: STEP, earlier: long("a" * 3000))
    assert_includes prompt, "### review_5 (approve, 3000 characters; read the file)\n#{"a" * 1000}\n" \
                            "[wf: 3000 characters in all; read the whole result: /state/blobs/ab]"
    refute_includes prompt, "a" * 1001
  end

  def test_a_result_at_the_limit_is_shown_whole
    text = "b" * Wf::Render::EARLIER_TEXT_LIMIT
    prompt = Wf::Render.turn(request: "r", step: STEP, earlier: long(text))
    assert_includes prompt, "### review_5 (approve)\n#{text}\n"
    refute_includes prompt, "[wf:"
  end

  def test_nothing_new_leaves_the_section_out
    refute_includes Wf::Render.turn(request: "r", step: STEP, earlier: [], fresh: false), "Earlier steps"
  end
end
