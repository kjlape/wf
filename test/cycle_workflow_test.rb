# frozen_string_literal: true

require "test_helper"
require_relative "support/acceptance"

# The repo's own `cycle` workflow (workflow.rb), driven through the real
# bin/cycle pick with stub tests and a stub deliver. The stub deliver stands in
# for dev's Status: edit landing on master: it marks the first iteration that
# is not started as done, and reports a per-iteration sha.
class CycleWorkflowTest < Minitest::Test
  include WfTestHelpers
  include PlayScript

  ROOT = File.expand_path("..", __dir__)
  DELIVER = <<~SH
    #!/bin/sh
    f=$(grep -l '^Status: not started' cycles/alpha/0[1-9]-*.md | head -1)
    sed -i 's/^Status: not started\\./Status: done./' "$f"
    echo "delivered wf/x to master at $(basename "$f" | cut -c1-2)abcdef"
  SH

  def files(second_status: "not started.")
    {
      "workflow.rb" => File.read(File.join(ROOT, "workflow.rb")),
      "bin/cycle" => File.read(File.join(ROOT, "bin/cycle")),
      "bin/test" => "#!/bin/sh\necho pass\n",
      "bin/deliver" => DELIVER,
      "cycles/alpha/00-overview.md" => "# alpha\n",
      "cycles/alpha/01-one.md" => "# 01\n\nStatus: not started.\n",
      "cycles/alpha/02-two.md" => "# 02\n\nStatus: #{second_status}\n"
    }
  end

  def post(exit, text) = turn_with({ "post" => { "exit" => exit, "text" => text } })
  def owner(exit, text) = [{ "post" => { "as" => "owner", "exit" => exit, "text" => text } }]
  def entered(events) = events.select { |e| e["type"] == "step.entered" }.map { |e| e["payload"]["to"] }

  def play_cycle(script, **opts, &)
    f = files(**opts)
    play({ "run" => { "workflow" => "cycle", "request" => "alpha" } }.merge(script),
         workflow: f.delete("workflow.rb"), files: f, &)
  end

  # Two iterations: a review bounce in the first, a question for the owner in
  # the second, then pick reports the cycle complete and the run ends done.
  def test_a_cycle_builds_every_iteration_and_asks_the_owner_a_question
    script = {
      "roles" => {
        "dev" => { "on_prompt" => [post("done", "v1"), post("done", "v2"),
                                   post("blocked", "A1 or A2?"), post("done", "built 02")] },
        "reviewer" => { "on_prompt" => [post("changes", "rename it"), post("approve", "ok"), post("approve", "ok")] }
      },
      "owner" => { "on_turn" => [owner("continue", "use A1")] }
    }
    play_cycle(script) do |at, events|
      assert_equal %w[pick_1 build_1 review_1 build_1 review_1 verify_1 deliver_1
                      pick_2 build_2 question_2 build_2 review_2 verify_2 deliver_2 pick_3 done], entered(events)
      assert_equal({ "cause" => "done", "rc" => 0 }, events.last["payload"])
      pinned = events.find { |e| e["type"] == "script.pinned" && e["payload"]["script"] == "pick" }
      assert_equal ["bin/cycle"], pinned["payload"]["files"].map { |f| f["path"] }

      prompts = at.adapter.prompts
      assert_includes prompts.find { |p| p[:role] == "dev" }[:text],
                      "Build cycles/alpha/01-one.md. Read cycles/alpha/00-overview.md first."
      reviews = prompts.select { |p| p[:role] == "reviewer" }.map { |p| p[:text] }
      assert_includes reviews.first, "Only this iteration: git diff $WF_BASE."
      assert_includes reviews.last, "Only this iteration: git diff 01abcdef..HEAD."
      last_build = prompts.select { |p| p[:role] == "dev" }.last[:text]
      assert_includes last_build, "Build cycles/alpha/02-two.md."
      assert_includes last_build, "use A1"
    end
  end

  # An iteration whose Status: says it waits on the owner is a checkpoint;
  # stop ends the run halted, and no agent starts on it.
  def test_an_owner_iteration_is_a_checkpoint_and_stop_halts_the_cycle
    script = {
      "roles" => { "dev" => { "on_prompt" => [post("done", "v1")] },
                   "reviewer" => { "on_prompt" => [post("approve", "ok")] } },
      "owner" => { "on_turn" => [owner("stop", "not yet")] }
    }
    play_cycle(script, second_status: "not started. Run by the owner.") do |at, events|
      assert_equal %w[pick_1 build_1 review_1 verify_1 deliver_1 pick_2 checkpoint_2], entered(events)
      assert_equal 1, at.adapter.prompts.count { |p| p[:role] == "dev" }
      assert_equal({ "cause" => "blocked", "reason" => "halted",
                     "message" => "the owner stopped the cycle at checkpoint_2", "rc" => 1 }, events.last["payload"])
    end
  end

  # Three rounds without delivery ask the owner before a fourth.
  def test_three_rounds_without_delivery_ask_the_owner
    script = {
      "roles" => { "dev" => { "on_prompt" => [post("done", "v")] * 3 },
                   "reviewer" => { "on_prompt" => [post("changes", "again")] * 3 } },
      "owner" => { "on_turn" => [owner("stop", "enough")] }
    }
    play_cycle(script) do |_at, events|
      assert_equal %w[pick_1] + (%w[build_1 review_1] * 3) + %w[rounds_1], entered(events)
      assert_equal "the owner stopped the cycle at rounds_1", events.last["payload"]["message"]
    end
  end
end
