# frozen_string_literal: true

require "test_helper"
require "support/acceptance"
require "wf/tui"

# `script :precheck, run: "...", fallback: :reviewer` (cycle
# hardening-and-promotion 02): the script decides the step when it is sure,
# with a JSON verdict on stdout, and hands it to the agent otherwise.
class FallbackTest < Minitest::Test
  include WfTestHelpers

  WORKFLOW = <<~RUBY
    agent :dev, launch: "claude"
    agent :reviewer, launch: "claude"
    script :precheck, run: "bin/precheck", fallback: :reviewer

    workflow :fix do
      step :build, by: :dev, prompt: "Implement the request."
      review = step :review, by: :precheck, prompt: "Review the change.", exits: [:approve, :changes]
      halt "sent back: \#{review.text}" if review.exit == :changes
    end
  RUBY

  BUILD = [{ "status" => "busy" }, { "post" => { "exit" => "done", "text" => "built" } }, { "status" => "idle" }].freeze

  def roles(review: "approve")
    { "dev" => { "on_prompt" => [BUILD] },
      "reviewer" => { "on_prompt" => [[{ "status" => "busy" }, { "post" => { "exit" => review, "text" => "reviewer: #{review}" } },
                                       { "status" => "idle" }]] } }
  end

  def precheck(body) = "#!/bin/sh\n#{body}\n"

  def play(script_body, workflow: WORKFLOW, roles: roles(), stop_after: nil)
    with_tmp do |tmp|
      dir = File.join(tmp, "at")
      FileUtils.mkdir_p(File.join(dir, "bin"))
      File.write(File.join(dir, "workflow.rb"), workflow)
      File.write(File.join(dir, "bin", "precheck"), precheck(script_body))
      File.chmod(0o755, File.join(dir, "bin", "precheck"))
      script = { "run" => { "workflow" => "fix", "request" => "do it" }, "status_after_launch" => "idle", "roles" => roles }
      script["stop_after"] = stop_after if stop_after
      File.write(File.join(dir, "script.yml"), script.to_yaml)
      work = File.join(tmp, "work")
      FileUtils.mkdir_p(work)
      at = AcceptanceRun.new(dir, work).call
      yield at, at.events
    end
  end

  def of(events, type) = events.select { |e| e["type"] == type }
  def reported(events, step) = of(events, "step.reported").select { |e| e.dig("payload", "step") == step }

  def test_the_script_decides_and_no_agent_is_asked
    play(%(echo '{"exit":"approve","text":"docs only"}')) do |at, events|
      assert_equal 0, at.rc
      r = reported(events, "review")
      assert_equal 1, r.size
      assert_equal ["runner", "approve"], [r.first["author"], r.first.dig("payload", "exit")]
      assert_equal "docs only", at.store.blob(r.first.dig("payload", "text_ref"))
      assert_equal ["dev"], at.adapter.launches.map { |l| l[:env]["WF_ROLE"] }
      assert_empty of(events, "step.escalated")
      assert_empty Wf::Signatures.project(events).anomalies
    end
  end

  def test_the_script_can_decide_any_exit_the_step_lists
    play(%(echo '{"exit":"changes","text":"nothing was committed"}')) do |at, events|
      assert_equal 1, at.rc
      assert_equal "sent back: nothing was committed", events.last.dig("payload", "message")
    end
  end

  def test_an_escalation_goes_to_the_agent_with_the_scripts_note
    play("echo 'lib/ changed; over to the reviewer'\nexit 2", roles: roles(review: "changes")) do |at, events|
      assert_equal 1, at.rc
      esc = of(events, "step.escalated")
      assert_equal 1, esc.size
      assert_equal %w[review reviewer], esc.first["payload"].values_at("step", "to")
      assert_equal "lib/ changed; over to the reviewer\n", at.store.blob(esc.first.dig("payload", "note_ref"))
      prompt = at.adapter.prompts.last[:text]
      assert_includes prompt, "Review the change."
      assert_includes prompt, "lib/ changed; over to the reviewer"
      assert_includes prompt, "bin/precheck"
      r = reported(events, "review")
      assert_equal [["agent:r-0001/reviewer", "changes"]], r.map { |e| [e["author"], e.dig("payload", "exit")] }
      assert_equal "sent back: reviewer: changes", events.last.dig("payload", "message")
      assert_empty Wf::Signatures.project(events).anomalies
    end
  end

  def test_whatever_is_not_a_verdict_escalates
    {
      "echo 'approve'" => /not a JSON verdict/,
      %(echo '{"exit":"merge","text":"x"}') => /answered "merge", which is not one of this step's exits \(approve, changes\)/,
      %(echo '{"exit":"blocked","text":"x"}') => /answered "blocked", which is not one of this step's exits/,
      %(echo '{"text":"x"}') => /not a JSON verdict/,
      "echo boom; exit 1" => /exited 1/
    }.each do |body, why|
      play(body) do |at, events|
        assert_equal 0, at.rc, body
        note = at.store.blob(of(events, "step.escalated").first.dig("payload", "note_ref"))
        assert_match why, note, body
        assert_equal "agent:r-0001/reviewer", reported(events, "review").first["author"], body
      end
    end
  end

  def test_the_script_gets_a_script_steps_input
    play(%(cat > "$WF_STATE_DIR/in.json"; echo '{"exit":"approve","text":"ok"}')) do |at, _|
      input = JSON.parse(File.read(File.join(at.store.root, "in.json")))
      assert_equal %w[r-0001 fix review do\ it], input.values_at("run", "workflow", "step", "request")
    end
  end

  def test_the_run_view_says_who_decided
    play(%(echo '{"exit":"approve","text":"ok"}')) do |at, _|
      view = Wf::Views::Run.build(at.store, run: "r-0001", now: Time.now)
      assert_equal ["dev", "script precheck"], view.steps.first(2).map(&:by)
    end
    play("echo 'over to you'; exit 2") do |at, _|
      view = Wf::Views::Run.build(at.store, run: "r-0001", now: Time.now)
      assert_equal "reviewer, after precheck escalated", view.steps[1].by
    end
  end

  def test_the_inbox_says_who_decided
    play(%(echo '{"exit":"changes","text":"nothing was committed"}')) do |at, _|
      entry = Wf::Views::Inbox.build(at.store, owner_key_id: nil, now: Time.now).first
      assert_equal "review changes (script precheck)", entry.decided
      text = Wf::Views::Inbox.render([entry], owner_key_id: nil, now: Time.now)
      assert_includes text, "\n         review changes (script precheck)\n"
      assert_includes Wf::Tui::Frame.row(entry, Time.now), "review changes (script precheck)"
    end
    play("echo 'over to you'; exit 2", roles: roles(review: "changes")) do |at, _|
      entry = Wf::Views::Inbox.build(at.store, owner_key_id: nil, now: Time.now).first
      assert_equal "review changes (reviewer, after precheck escalated)", entry.decided
    end
  end

  def test_runs_without_a_fallback_say_nothing_more_in_the_inbox
    play(%(echo '{"exit":"changes","text":"x"}'), workflow: WORKFLOW.sub(", fallback: :reviewer", "")
                                                                      .sub(' prompt: "Review the change.",', "")
                                                                      .sub("exits: [:approve, :changes]", "exits: [:done]")
                                                                      .sub("review.exit == :changes", "true")) do |at, _|
      entry = Wf::Views::Inbox.build(at.store, owner_key_id: nil, now: Time.now).first
      assert_nil entry.decided
    end
  end

  def test_a_run_that_died_in_the_escalated_turn_resumes_with_the_reviewer
    roles = roles()
    roles["reviewer"]["on_prompt"] = [[{ "status" => "busy" }, { "wait" => 2 },
                                       { "post" => { "exit" => "approve", "text" => "fine" } }, { "status" => "idle" }]]
    play("echo 'over to you'; exit 2", roles: roles,
                                       stop_after: { "type" => "turn.started", "role" => "reviewer" }) do |at, events|
      assert_equal 0, at.rc
      assert_equal 1, of(events, "step.escalated").size, "the script is not run again"
      assert_equal 1, of(events, "script.started").size
      assert_equal "agent:r-0001/reviewer", reported(events, "review").last["author"]
      refute_includes events.last(1).map { |e| e.dig("payload", "reason") }, "diverged"
    end
  end

  def test_declaring_a_fallback
    load = ->(src) { Wf::DSL.load(src, path: "workflow.rb", digest: "d") }
    d = load.(WORKFLOW)
    assert_equal "reviewer", d.script(:precheck).fallback
    assert_nil load.(%(script :t, run: "bin/t"\nworkflow(:w) { }\n)).script(:t).fallback
    err = assert_raises(Wf::DSL::Error) { load.(%(script :p, run: "bin/p", fallback: :nobody\nworkflow(:w) { }\n)) }
    assert_match(/\Aworkflow\.rb:1: script :p: fallback: :nobody is not a declared agent/, err.message)
    err = assert_raises(Wf::DSL::Error) do
      load.(%(human :owner\nscript :p, run: "bin/p", fallback: :owner\nworkflow(:w) { }\n))
    end
    assert_match(/fallback: :owner is not a declared agent/, err.message)
  end

  def test_a_fallback_step_needs_a_prompt
    play(%(echo '{"exit":"approve","text":"ok"}'), workflow: WORKFLOW.sub(' prompt: "Review the change.",', "")) do |at, events|
      assert_equal 2, at.rc
      assert_match(/step :review: prompt: must be a string/, events.last.dig("payload", "reason"))
    end
  end
end
