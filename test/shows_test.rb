# frozen_string_literal: true

require "test_helper"
require "support/acceptance"

# Cycle prompt-shaping 03: `step ..., shows: [result, ...]` picks a turn's
# earlier results from the Results the workflow's Ruby holds.
class ShowsTest < Minitest::Test
  include WfTestHelpers
  include PlayScript

  TOP = <<~RUBY
    agent :dev,      launch: "claude"
    agent :reviewer, launch: "claude"
    script :tests,   run: "echo all green"
  RUBY

  def post(exit_name, text) = turn_with({ "post" => { "exit" => exit_name, "text" => text } })
  def workflow(body, top: TOP) = "#{top}\nworkflow :fix do\n#{body}end\n"

  def roles(dev: [post("done", "built")], reviewer: [post("done", "ok")])
    { "roles" => { "dev" => { "on_prompt" => dev }, "reviewer" => { "on_prompt" => reviewer } } }
  end

  def test_a_result_carries_the_ref_of_its_report
    body = <<~RUBY
      b = step :build, by: :dev, prompt: "Build."
      step :review, by: :reviewer, prompt: "ref=\#{b.ref}"
    RUBY
    play(roles, workflow: workflow(body)) do |at, _events|
      report = at.events.find { |e| e["type"] == "step.reported" }
      assert_includes at.adapter.prompts.last[:text], "ref=#{report["id"]}"
    end
  end

  def test_a_result_compares_equal_without_its_ref
    a = Wf::Result.new(step: :build, exit: :done, text: "x", ref: "r-1:5")
    assert_equal Wf::Result.new(step: :build, exit: :done, text: "x", ref: "r-1:9"), a
    assert_equal Wf::Result.new(step: :build, exit: :done, text: "x"), a
  end

  def test_shows_lists_exactly_the_chosen_results
    body = <<~RUBY
      b = step :build, by: :dev, prompt: "Build."
      step :verify, by: :tests
      step :review, by: :reviewer, prompt: "Review.", shows: [b]
    RUBY
    play(roles, workflow: workflow(body)) do |at, _events|
      assert_equal 0, at.rc
      prompt = at.adapter.prompts.last[:text]
      assert_includes prompt, "## Earlier steps (chosen for this step)\n\n### build (done)\nbuilt\n"
      refute_includes prompt, "all green"
    end
  end

  def test_shows_keeps_the_base_line_with_a_worktree
    body = <<~RUBY
      b = step :build, by: :dev, prompt: "Build."
      step :review, by: :reviewer, prompt: "Review.", shows: [b]
    RUBY
    play(roles, workflow: "worktree\n#{workflow(body)}") do |at, _events|
      head = at.events.find { |e| e["type"] == "worktree.created" }["payload"]["head"]
      assert_includes at.adapter.prompts.last[:text],
                      "## Earlier steps (chosen for this step)\nThe run started from commit #{head} ($WF_BASE)"
    end
  end

  def test_shows_empty_leaves_the_section_out
    body = <<~RUBY
      step :build, by: :dev, prompt: "Build."
      step :review, by: :reviewer, prompt: "Review.", shows: []
    RUBY
    play(roles, workflow: workflow(body)) do |at, _events|
      refute_includes at.adapter.prompts.last[:text], "Earlier steps"
    end
  end

  def test_shows_a_step_that_ran_twice_by_the_result_given
    body = <<~RUBY
      first = step :build, by: :dev, prompt: "Build."
      step :build, by: :dev, prompt: "Build again."
      step :review, by: :reviewer, prompt: "Review.", shows: [first]
    RUBY
    play(roles(dev: [post("done", "one"), post("done", "two")]), workflow: workflow(body)) do |at, _events|
      prompt = at.adapter.prompts.last[:text]
      assert_includes prompt, "### build (done)\none"
      refute_includes prompt, "two"
    end
  end

  def test_an_owner_step_with_shows_records_the_results_in_its_prompt
    top = %(agent :reviewer, launch: "claude"\nhuman :owner\n)
    body = <<~RUBY
      r = step :review, by: :reviewer, prompt: "Review."
      step :approve, by: :owner, prompt: "Ship it?", shows: [r]
    RUBY
    script = { "roles" => { "reviewer" => { "on_prompt" => [post("done", "Looks right.")] } },
               "owner" => { "on_turn" => [[{ "post" => { "as" => "owner", "exit" => "done", "text" => "yes" } }]] } }
    play(script, workflow: workflow(body, top: top)) do |at, _events|
      assert_equal 0, at.rc
      turn = at.events.select { |e| e["type"] == "turn.started" }.last
      prompt = at.store.blob(turn["payload"]["prompt_ref"])
      assert prompt.start_with?("Ship it?")
      assert_includes prompt, "### review (done)\nLooks right."
    end
  end

  # What goes out through a hook shows the results whole, so the log says which
  # they are, and what the prompt says before them.
  def test_an_owner_step_with_shows_records_which_results_it_shows
    top = %(agent :reviewer, launch: "claude"\nhuman :owner\n)
    body = <<~RUBY
      r = step :review, by: :reviewer, prompt: "Review."
      step :approve, by: :owner, prompt: "Ship it?", shows: [r]
    RUBY
    script = { "roles" => { "reviewer" => { "on_prompt" => [post("done", "Looks right.")] } },
               "owner" => { "on_turn" => [[{ "post" => { "as" => "owner", "exit" => "done", "text" => "yes" } }]] } }
    play(script, workflow: workflow(body, top: top)) do |at, _events|
      turn = at.events.select { |e| e["type"] == "turn.started" }.last["payload"]
      review = at.events.find { |e| e["type"] == "step.reported" }
      assert_equal [review["id"]], turn["shows"]
      opening = at.store.blob(turn["opening_ref"])
      assert_equal "Ship it?\n\n## Earlier steps (chosen for this step)\n", opening
      assert at.store.blob(turn["prompt_ref"]).start_with?(opening)
    end
  end

  def test_an_owner_step_without_shows_is_unchanged
    top = %(agent :reviewer, launch: "claude"\nhuman :owner\n)
    body = <<~RUBY
      step :review, by: :reviewer, prompt: "Review."
      step :approve, by: :owner, prompt: "Ship it?"
    RUBY
    script = { "roles" => { "reviewer" => { "on_prompt" => [post("done", "Looks right.")] } },
               "owner" => { "on_turn" => [[{ "post" => { "as" => "owner", "exit" => "done", "text" => "yes" } }]] } }
    play(script, workflow: workflow(body, top: top)) do |at, _events|
      turn = at.events.select { |e| e["type"] == "turn.started" }.last
      assert_equal "Ship it?", at.store.blob(turn["payload"]["prompt_ref"])
      assert_empty turn["payload"].keys & %w[shows opening_ref]
    end
  end

  def test_shows_must_be_a_list_of_results_from_this_run
    message = "step :review: shows: must be a list of results that step returned, got"
    other = %(Wf::Result.new(step: :build, exit: :done, text: "x", ref: "r-other:3"))
    ['"build"', "[:build]", "[nil]", "[#{other}]"].each do |bad|
      body = %(  step :review, by: :reviewer, prompt: "Review.", shows: #{bad}\n)
      play(roles(reviewer: []), workflow: workflow(body)) do |at, events|
        assert_equal 2, at.rc
        assert_match(/\Aworkflow\.rb:6: #{Regexp.escape(message)} /, events.last["payload"]["reason"], bad)
      end
    end
  end

  def test_a_script_does_not_take_shows
    body = %(  step :verify, by: :tests, shows: []\n)
    play(roles(dev: [], reviewer: []), workflow: workflow(body)) do |at, events|
      assert_equal 2, at.rc
      assert_match(/\Aworkflow\.rb:6: step :verify: unknown option :shows/, events.last["payload"]["reason"])
    end
  end

  def test_a_result_in_a_scripts_input_is_its_step_exit_and_text_path
    top = %(agent :reviewer, launch: "claude"\nscript :probe, run: "cat > input.json; echo ok"\n)
    body = <<~RUBY
      review = step :review, by: :reviewer, prompt: "Review.", exits: [:approve, :changes]
      step :deliver, by: :probe, input: { review: review, note: "n" }
    RUBY
    play(roles(reviewer: [post("approve", "Ship it.")]), workflow: workflow(body, top: top)) do |at, _events|
      assert_equal 0, at.rc
      report = at.events.find { |e| e["type"] == "step.reported" }
      input = JSON.parse(File.read(File.join(at.events.find { |e| e["type"] == "script.started" }["payload"]["cwd"], "input.json")))
      assert_equal({ "review" => { "step" => "review", "exit" => "approve",
                                   "text_path" => at.store.blob_path(report["payload"]["text_ref"]) }, "note" => "n" },
                   input["input"])
    end
  end
end
