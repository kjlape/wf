# frozen_string_literal: true

require "test_helper"
require "support/acceptance"

# A detach asked for just after a prompt is typed (cycle detach 03). The mux
# says idle until the agent starts on it, and the daemon's runner, which
# adopts the tab, takes an idle agent for one that finished and reminds it.
# So the terminal's runner holds on until the agent starts, for a while.
class DetachPromptTest < Minitest::Test
  include WfTestHelpers

  WORKFLOW = <<~RUBY
    agent :dev, launch: "claude"
    human :owner

    workflow :fix do
      step :build, by: :dev, prompt: "Implement the request."
    end
  RUBY

  STARTS_LATE = [{ "wait" => 3 }, { "status" => "busy" }, { "wait" => 3 },
                 { "post" => { "exit" => "done", "text" => "built" } }, { "status" => "idle" }].freeze
  ASKS = [{ "status" => "busy" }, { "ask" => { "text" => "Tabs?" } }, { "status" => "idle" }].freeze

  # The request of an owner who detaches once the log has an event of type.
  Asked = Struct.new(:at, :type) do
    def request = at.events.any? { |e| e["type"] == type } ? { by: "owner", via: "command" } : nil
    # The runner's handover: no Ctrl-C here.
    def hold_interrupts = nil
  end

  # Runs until the runner lets the run go, then as the daemon resumes it.
  # Yields the run before that, and returns its events at the end.
  def detached(on_prompt, owner: nil, asked: "turn.started")
    at_run(on_prompt, owner) do |a, start|
      start.call { a.detach_check = Asked.new(a, asked) }
      assert_equal ["run.detached", "agent"], [a.events.last["type"], a.events.last.dig("payload", "waiting")]
      yield a.events if block_given?

      a.resume_again
      assert_equal 0, a.rc, a.log.string
      a.events
    end
  end

  # Yields the run, set up, and what starts it.
  def at_run(on_prompt, owner)
    with_tmp do |tmp|
      dir = File.join(tmp, "at")
      FileUtils.mkdir_p(dir)
      File.write(File.join(dir, "workflow.rb"), WORKFLOW)
      script = { "run" => { "workflow" => "fix", "request" => "do it" }, "on_prompt" => on_prompt, "owner" => owner }
      File.write(File.join(dir, "script.yml"), JSON.parse(JSON.generate(script)).to_yaml)
      work = File.join(tmp, "work")
      FileUtils.mkdir_p(work)
      at = AcceptanceRun.new(dir, work)
      yield at, ->(&setup) { at.call(&setup) }
    end
  end

  def waited(events, type)
    from, to = [type, "run.detached"].map { |t| Time.parse(events.reverse.find { |e| e["type"] == t }["ts"]) }
    to - from
  end

  def outcomes(events) = events.filter_map { |e| e.dig("payload", "outcome") if e["type"] == "turn.ended" }

  def test_the_run_moves_once_the_agent_starts_on_its_prompt
    events = detached([STARTS_LATE])
    assert_equal ["reported"], outcomes(events), "no reminder"
  end

  def test_the_run_moves_once_the_agent_starts_on_the_owners_answer
    owner = { "on_question" => [[{ "reply" => { "text" => "Spaces." } }]] }
    events = detached([ASKS, STARTS_LATE], owner: owner, asked: "question.delivered")
    assert_equal ["reported"], outcomes(events), "no reminder"
  end

  def test_the_run_moves_anyway_when_the_agent_does_not_start_and_the_agent_is_reminded
    events = detached([[], STARTS_LATE]) do |before|
      assert_in_delta Wf::Executors::Agent::PROMPT_GRACE, waited(before, "turn.started"), 1
    end
    assert_equal %w[no_result reported], outcomes(events)
  end

  # An agent that keeps working once the owner has answered: the answer is
  # typed in by the daemon's runner, once the agent is idle.
  WORKS_ON = [{ "status" => "busy" }, { "ask" => { "text" => "Tabs?" } }, { "wait" => 4 }, { "status" => "idle" }].freeze
  ANSWERED = { "on_question" => [[{ "reply" => { "text" => "Spaces." } }]] }.freeze

  def test_the_run_moves_while_the_agent_works_on_past_the_owners_answer
    events = detached([WORKS_ON, STARTS_LATE], owner: ANSWERED, asked: "question.answered") do |before|
      assert_equal 0, before.count { |e| e["type"] == "question.delivered" }
    end
    assert_equal 1, events.count { |e| e["type"] == "question.delivered" }
    assert_equal ["reported"], outcomes(events), "no reminder"
  end

  def test_a_stop_wins_over_a_detach_then
    at_run([WORKS_ON, STARTS_LATE], ANSWERED) do |a, start|
      start.call { a.detach_check = a.stop_check = Asked.new(a, "question.answered") }
      types = a.events.map { |e| e["type"] }
      assert_equal [0, 0, 1], [a.rc, types.count("run.detached"), types.count("question.delivered")], a.log.string
    end
  end
end
