# frozen_string_literal: true

require "test_helper"
require "support/acceptance"

# Cycle mvp-closeout 01: `wf show` lists the cleanup like a script step.
class CleanupShowTest < Minitest::Test
  include WfTestHelpers
  include PlayScript

  SOURCE = <<~RUBY
    script :ok, run: "true"
    script :teardown, run: "bin/teardown"
    cleanup :teardown

    workflow :fix do
      step :verify, by: :ok
    end
  RUBY

  def view(at) = Wf::Views::Run.build(at.store, run: "r-0001", now: at.clock.now)

  def test_the_cleanup_is_a_row_after_the_steps_with_its_output
    play({ "on_prompt" => [] }, workflow: SOURCE, files: { "bin/teardown" => "#!/bin/sh\necho torn down\n" }) do |at, _|
      v = view(at)
      assert_equal [["verify", "script true", "done"], ["done", nil, nil], ["cleanup", "script teardown", "done"]],
                   v.steps.map { |s| [s.step, s.by, s.outcome] }
      row = v.steps.last
      assert_equal ["done", "torn down\n"], [row.trigger, at.store.blob(row.ref)]
      assert_match(/^  cleanup +script teardown +done +done /, Wf::Views::Run.render(v))
    end
  end

  def test_a_failed_cleanup_says_failed
    play({ "on_prompt" => [] }, workflow: SOURCE, files: { "bin/teardown" => "#!/bin/sh\nexit 1\n" }) do |at, _|
      assert_equal "failed", view(at).steps.last.outcome
    end
  end

  # The runner died during its cleanup: the log has no cleanup.ended.
  def test_a_cleanup_with_no_end_in_a_running_run_is_open
    Dir.mktmpdir("wf-cleanup-show") do |tmp|
      store = Wf::Store.new(File.join(File.realpath(tmp), ".wf"), clock: Wf::FakeClock.new)
      a = ->(type, payload) { store.append("r-1", type: type, author: "runner", payload: payload) }
      a.("workflow.bound", { "workflow" => "fix", "digest" => "d", "cleanup" => "teardown" })
      a.("run.started", { "cause" => "start" })
      a.("step.entered", { "from" => nil, "to" => "verify", "trigger" => "start", "script" => true })
      a.("cleanup.started", { "script" => "teardown", "command" => "bin/teardown", "pins" => [] })
      v = Wf::Views::Run.build(store, run: "r-1", now: Wf::FakeClock.new.now)
      assert_equal [["verify", nil], ["cleanup", "open"]], v.steps.map { |s| [s.step, s.outcome] }
    end
  end
end
