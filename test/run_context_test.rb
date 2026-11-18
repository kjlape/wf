# frozen_string_literal: true

require "test_helper"
require "support/acceptance"

# The workflow block runs at run time as plain Ruby around one primitive,
# `step`, which returns the recorded result.
class RunContextTest < Minitest::Test
  include WfTestHelpers
  include PlayScript

  def done(text = "ok") = turn_with({ "post" => { "exit" => "done", "text" => text } })
  def post(exit_name, text) = turn_with({ "post" => { "exit" => exit_name, "text" => text } })

  def workflow(body, top: %(agent :dev, launch: "claude"\n))
    "#{top}\nworkflow :fix do\n#{body}end\n"
  end

  def entered(events) = events.select { |e| e["type"] == "step.entered" }.map { |e| e["payload"] }

  def test_step_returns_the_result_to_ruby
    body = <<~RUBY
      r = step :build, by: :dev, prompt: "Build."
      step :echo, by: :dev, prompt: "You said: \#{r.text} (\#{r.exit.inspect}, \#{r.step.inspect})"
    RUBY
    play({ "on_prompt" => [done("built it"), done] }, workflow: workflow(body)) do |at, _events|
      assert_equal 0, at.rc
      assert_includes at.adapter.prompts.last[:text], "You said: built it (:done, :build)"
    end
  end

  def test_a_listed_exit_is_returned_and_an_unlisted_one_ends_the_run_blocked
    body = <<~RUBY
      r = step :build, by: :dev, prompt: "Build.", exits: [:done, :question]
      step :answer, by: :dev, prompt: "Answer: \#{r.text}" if r.exit == :question
    RUBY
    play({ "on_prompt" => [post("question", "which file?"), done] }, workflow: workflow(body)) do |at, events|
      assert_equal 0, at.rc
      assert_equal [nil, "build", "answer"], entered(events).map { |e| e["from"] }
      first = entered(events).first
      assert_equal %w[done question blocked], first["exits"], "the offered exits are recorded when not the default"
      assert_includes at.adapter.prompts.first[:text], "wf post step.reported exit=question"
      refute entered(events).last.key?("exits")
    end
    play({ "on_prompt" => [post("blocked", "stuck")] }, workflow: workflow(body)) do |at, events|
      assert_equal 1, at.rc
      assert_equal({ "cause" => "blocked", "reason" => "exit_blocked", "rc" => 1 }, events.last["payload"])
    end
  end

  def test_loops_and_repeated_step_names
    body = <<~RUBY
      loop do
        r = step :build, by: :dev, prompt: "Build.", exits: [:done, :again]
        break if r.exit == :done
      end
    RUBY
    play({ "on_prompt" => [post("again", "one"), post("again", "two"), done("three")] },
         workflow: workflow(body)) do |at, events|
      assert_equal 0, at.rc
      assert_equal [[nil, "build", "start"], %w[build build again], %w[build build again], %w[build done done]],
                   entered(events).map { |e| e.values_at("from", "to", "trigger") }
      # One role in one tab: its own results are already there, so nothing repeats.
      refute_includes at.adapter.prompts.last[:text], "## Earlier steps"
    end
  end

  def test_a_script_exit_can_be_handled_in_ruby
    top = %(agent :dev, launch: "claude"\nscript :check, run: "echo nope; exit 1"\n)
    body = <<~RUBY
      r = step :verify, by: :check, exits: [:done, :failed]
      step :fix, by: :dev, prompt: "Fix: \#{r.text}" if r.exit == :failed
    RUBY
    play({ "on_prompt" => [done] }, workflow: workflow(body, top: top)) do |at, _events|
      assert_equal 0, at.rc
      assert_includes at.adapter.prompts.first[:text], "Fix: nope"
    end
  end

  def test_limits_apply_from_where_they_are_called
    body = %(  limits no_result_retries: 0\n  step :build, by: :dev, prompt: "Build."\n)
    play({ "on_prompt" => [turn_with] }, workflow: workflow(body)) do |at, events|
      assert_equal 1, at.rc
      assert_equal "no_result", events.last["payload"]["reason"]
      assert_equal 1, types(events).count("turn.started")
    end
  end

  def test_a_block_with_no_steps_ends_done
    play({}, workflow: workflow("  nil\n")) do |at, events|
      assert_equal 0, at.rc
      assert_equal [{ "from" => nil, "to" => "done", "trigger" => "start", "cause_ref" => "#1", "guards" => [],
                      "round" => 0, "turn" => 0 }], entered(events)
    end
  end

  def test_an_owner_who_answers_blocked_ends_the_run_blocked
    top = %(human :owner\n)
    play({ "owner" => { "on_turn" => [[{ "post" => { "as" => "owner", "exit" => "blocked", "text" => "not now" } }]] } },
         workflow: workflow(%(  step :ask, by: :owner, prompt: "Go?"\n), top: top)) do |at, events|
      assert_equal 1, at.rc
      assert_equal "exit_blocked", events.last["payload"]["reason"]
      assert_equal "not now", at.normalized_projection["result"]
    end
  end

  def test_a_workflow_with_a_human_is_refused_without_the_owner_key
    with_tmp do |tmp|
      definition, = trusted_definition(tmp, workflow(%(  nil\n), top: %(human :owner\n)))
      store = Wf::Store.new(File.join(tmp, ".wf"), clock: Wf::FakeClock.new)
      runner = Wf::Runner.new(store: store, definition: definition, workflow: definition.workflow(:fix),
                              adapter: Wf::Adapters::Fake.new({}, clock: Wf::FakeClock.new, post: nil),
                              clock: Wf::FakeClock.new, invocation_dir: tmp,
                              wf_bin_dir: Wf::CLI::BIN_DIR, log: StringIO.new)
      err = assert_raises(Wf::Runner::Error) { runner.start("go", run: "r-0001") }
      assert_match(/workflow\.rb:1: human :owner needs the owner's key, and there is none\. Run: wf owner init/, err.message)
      assert_empty store.runs, "refused before any event"
    end
  end

  def assert_run_error(body, pattern, top: %(agent :dev, launch: "claude"\n))
    play({}, workflow: workflow(body, top: top)) do |at, events|
      assert_equal 2, at.rc
      assert_equal "error", events.last["payload"]["cause"]
      assert_match pattern, events.last["payload"]["reason"]
    end
  end

  def test_step_errors_name_the_file_and_line_when_the_call_runs
    assert_run_error(%(  step :build, by: :devv, prompt: "x"\n),
                     /\Aworkflow\.rb:4: step :build: by: :devv is not a declared collaborator \(declared: :dev\)/)
    assert_run_error(%(  step :build, by: :dev, prompt: "x", requires: :tests\n),
                     /\Aworkflow\.rb:4: step :build: unknown option :requires/)
    assert_run_error(%(  step :build, by: :dev\n), /\Aworkflow\.rb:4: step :build: prompt: must be a string/)
    assert_run_error(%(  step :done, by: :dev, prompt: "x"\n), /\Aworkflow\.rb:4: step :done: the name "done" is reserved/)
    assert_run_error(%(  step :b, by: :dev, prompt: "x", exits: ["Bad Exit"]\n),
                     /\Aworkflow\.rb:4: step :b: exits: must be a list of lower-case names/)
    assert_run_error(%(  limits poll: 3\n), /\Aworkflow\.rb:4: limits: unknown option :poll/)
    assert_run_error(%(  step :v, by: :t, prompt: "x"\n), /\Aworkflow\.rb:4: step :v: unknown option :prompt/,
                     top: %(script :t, run: "true"\n))
    assert_run_error(%(  step :v, by: :t, input: "x"\n), /\Aworkflow\.rb:4: step :v: input: must be a hash, got "x"/,
                     top: %(script :t, run: "true"\n))
    assert_run_error(%(  step :build, by: :dev, prompt: "x", input: {}\n), /\Aworkflow\.rb:4: step :build: unknown option :input/)
    assert_run_error(%(  step :v, by: :t, exits: [:done, :maybe]\n),
                     /\Aworkflow\.rb:4: step :v: a script exits only done, escalate or failed/, top: %(script :t, run: "true"\n))
  end

  def test_by_script_inline_points_at_the_declaration
    assert_run_error(%(  step :verify, by: :script, run: "bin/test"\n),
                     /\Aworkflow\.rb:4: step :verify: by: :script is not a declared collaborator.*script :name, run:/)
  end

  def test_a_ruby_error_in_the_block_ends_the_run_error_naming_the_line
    assert_run_error(%(  x = 1\n  nonsense_call(x)\n), /\Aworkflow\.rb:5: NoMethodError: undefined method 'nonsense_call'/)
  end

  def test_a_users_rescue_does_not_swallow_the_end_of_the_run
    body = <<~RUBY
      begin
        step :build, by: :dev, prompt: "Build."
      rescue StandardError
        step :never, by: :dev, prompt: "unreachable"
      end
    RUBY
    play({ "on_prompt" => [post("blocked", "no")] }, workflow: workflow(body)) do |at, events|
      assert_equal 1, at.rc
      assert_equal "exit_blocked", events.last["payload"]["reason"]
    end
  end

  def test_halt_ends_the_run_blocked_with_its_message_and_nothing_after_it_runs
    body = <<~RUBY
      step :build, by: :dev, prompt: "Build."
      halt "too many rounds"
      step :never, by: :dev, prompt: "unreachable"
    RUBY
    play({ "on_prompt" => [done, done] }, workflow: workflow(body)) do |at, events|
      assert_equal 1, at.rc
      assert_equal({ "cause" => "blocked", "reason" => "halted", "message" => "too many rounds", "rc" => 1 },
                   events.last["payload"])
      assert_equal %w[build], entered(events).map { |e| e["to"] }
      assert_equal done.size, at.adapter.unplayed, "the step after halt never ran"
    end
  end

  def test_halt_as_the_first_statement_ends_the_run_before_any_step
    play({}, workflow: workflow(%(  halt "not today"\n))) do |at, events|
      assert_equal 1, at.rc
      assert_equal %w[workflow.bound run.started run.ended], types(events)
      assert_equal "halted", events.last["payload"]["reason"]
    end
  end

  def test_a_halt_message_is_cut_to_300_characters
    play({}, workflow: workflow(%(  halt "x" * 400\n))) do |_at, events|
      assert_equal "x" * 300, events.last["payload"]["message"]
    end
  end

  def test_halt_needs_a_non_empty_string
    assert_run_error(%(  halt :why\n), /\Aworkflow\.rb:4: halt: the message must be a non-empty string, got :why/)
    assert_run_error(%(  halt ""\n), /\Aworkflow\.rb:4: halt: the message must be a non-empty string/)
    assert_run_error(%(  halt "  "\n), /\Aworkflow\.rb:4: halt: the message must be a non-empty string/)
  end

  def test_entries_counts_this_runs_entries_of_a_step_from_the_log
    top = %(agent :dev, launch: "claude"\nhuman :owner\n)
    body = <<~RUBY
      seen = []
      loop do
        seen << entries(:build) << entries("approve")
        step :build, by: :dev, prompt: "Build."
        seen << entries(:build)
        ok = step :approve, by: :owner, prompt: "Ship it?", exits: [:approve, :changes]
        break if ok.exit == :approve
      end
      step :report, by: :dev, prompt: "seen \#{seen.inspect}, approve \#{entries(:approve)}, never \#{entries(:never)}"
    RUBY
    owner = { "on_turn" => [[{ "post" => { "as" => "owner", "exit" => "changes", "text" => "again" } }],
                            [{ "post" => { "as" => "owner", "exit" => "approve", "text" => "ok" } }]] }
    play({ "on_prompt" => [done, done, done], "owner" => owner }, workflow: workflow(body, top: top)) do |at, _events|
      assert_equal 0, at.rc
      assert_includes at.adapter.prompts.last[:text], "seen [0, 0, 1, 1, 1, 2], approve 2, never 0"
    end
  end

  def test_a_cap_in_ruby_lets_three_rounds_run_and_halts_before_the_fourth
    body = <<~RUBY
      loop do
        halt "\#{entries(:build)} rounds without delivery; over to the owner" if entries(:build) >= 3
        r = step :build, by: :dev, prompt: "Build.", exits: [:done, :again]
        break if r.exit == :done
      end
    RUBY
    play({ "on_prompt" => [post("again", "1"), post("again", "2"), post("again", "3")] },
         workflow: workflow(body)) do |at, events|
      assert_equal 1, at.rc
      assert_equal %w[build build build], entered(events).map { |e| e["to"] }
      assert_equal({ "cause" => "blocked", "reason" => "halted",
                     "message" => "3 rounds without delivery; over to the owner", "rc" => 1 }, events.last["payload"])
    end
  end

  def test_entries_needs_a_step_name
    assert_run_error(%(  entries(3)\n), /\Aworkflow\.rb:4: entries name must be a symbol, got 3/)
    assert_run_error(%(  entries(:done)\n), /\Aworkflow\.rb:4: entries :done: the name "done" is reserved/)
  end

  RUNAWAY = <<~RUBY
    loop do
      step :build, by: :dev, prompt: "Build."
      r = step :review, by: :dev, prompt: "Review.", exits: [:approve, :changes]
      break if r.exit == :approve
    end
  RUBY

  def rounds(n) = (1..n).flat_map { |i| [done("built #{i}"), post("changes", "again #{i}")] }

  def test_a_runaway_loop_ends_blocked_at_the_default_step_cap_before_a_sixth_entry
    play({ "on_prompt" => rounds(5) }, workflow: workflow(RUNAWAY)) do |at, events|
      assert_equal 1, at.rc
      assert_equal %w[build review] * 5, entered(events).map { |e| e["to"] }
      assert_equal({ "cause" => "blocked", "reason" => "step_limit",
                     "message" => "step build would be entered a 6th time (max_step_entries 5)", "rc" => 1 },
                   events.last["payload"])
      assert_equal 0, at.adapter.unplayed, "every round in the fake was played, and no sixth turn started"
      assert_equal 10, types(events).count("turn.started")
    end
  end

  def test_limits_max_step_entries_changes_the_cap_or_turns_it_off
    play({ "on_prompt" => rounds(2) }, workflow: workflow("  limits max_step_entries: 2\n#{RUNAWAY}")) do |at, events|
      assert_equal 1, at.rc
      assert_equal %w[build review] * 2, entered(events).map { |e| e["to"] }
      assert_equal "step build would be entered a 3rd time (max_step_entries 2)", events.last["payload"]["message"]
    end
    script = rounds(6)
    script[-1] = post("approve", "fine")
    play({ "on_prompt" => script }, workflow: workflow("  limits max_step_entries: nil\n#{RUNAWAY}")) do |at, events|
      assert_equal 0, at.rc
      assert_equal 6, entered(events).count { |e| e["to"] == "build" }
    end
  end

  def test_max_step_entries_must_be_nil_or_a_positive_integer
    [0, -1, 2.5, "5", :five].each do |bad|
      assert_run_error(%(  limits max_step_entries: #{bad.inspect}\n),
                       /\Aworkflow\.rb:4: limits max_step_entries: must be nil or a positive integer, got #{Regexp.escape(bad.inspect)}/)
    end
  end
end
