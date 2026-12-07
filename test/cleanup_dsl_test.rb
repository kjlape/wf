# frozen_string_literal: true

require "test_helper"

# Cycle mvp-closeout 01: `cleanup :name` names the declared script that runs
# once a run is over.
class CleanupDslTest < Minitest::Test
  def load(source) = Wf::DSL.load(source, path: "workflow.rb", digest: "d")

  def assert_error(source, pattern)
    err = assert_raises(Wf::DSL::Error) { load(source) }
    assert_match pattern, err.message
  end

  def test_cleanup_names_a_declared_script
    d = load(%(script :teardown, run: "bin/teardown"\ncleanup :teardown\nworkflow(:f) {}))
    assert_equal "teardown", d.cleanup.script
    assert_nil load(%(workflow(:f) {})).cleanup
  end

  def test_the_script_may_be_declared_after_the_cleanup
    d = load(%(cleanup :teardown\nscript :teardown, run: "bin/teardown"\nworkflow(:f) {}))
    assert_equal "teardown", d.cleanup.script
  end

  def test_a_cleanup_that_names_nothing_or_a_non_script_is_refused
    assert_error(%(\ncleanup :gone\nworkflow(:f) {}), /\Aworkflow\.rb:2: cleanup: :gone is not a declared script/)
    assert_error(%(agent :dev, launch: "x"\ncleanup :dev\nworkflow(:f) {}),
                 /\Aworkflow\.rb:2: cleanup: :dev is not a declared script/)
    assert_error(%(cleanup nil\nworkflow(:f) {}), /\Aworkflow\.rb:1: cleanup name must be a symbol/)
  end

  # Nothing can take the step over once the run is ending.
  def test_a_cleanup_script_has_no_fallback
    assert_error(%(agent :dev, launch: "x"\nscript :t, run: "t", fallback: :dev\ncleanup :t\nworkflow(:f) {}),
                 /\Aworkflow\.rb:3: cleanup: :t has a fallback:, and a cleanup has no agent/)
  end

  def test_one_cleanup_per_workflow_file
    assert_error(%(script :t, run: "t"\ncleanup :t\ncleanup :t\nworkflow(:f) {}),
                 /\Aworkflow\.rb:3: cleanup is declared twice/)
  end
end
