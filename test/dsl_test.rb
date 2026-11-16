# frozen_string_literal: true

require "test_helper"

# Definition-time validation names the workflow file and line.
class DslTest < Minitest::Test
  include WfTestHelpers

  def load(source) = Wf::DSL.load(source, path: "workflow.rb", digest: "d")

  def assert_error(source, pattern)
    err = assert_raises(Wf::DSL::Error) { load(source) }
    assert_match pattern, err.message
    err
  end

  def test_hello_world_loads_and_is_frozen
    d = load(HELLO)
    assert d.frozen?
    wf = d.workflow(:fix)
    assert wf.frozen?
    step = wf.first_step
    assert_equal ["build", :agent, "dev", %w[done blocked]], [step.name, step.kind, step.by, step.exits]
    assert_equal [%w[done done], %w[blocked blocked]], step.edges.map { |e| [e.trigger, e.target] }
    assert_equal :herdr, d.mux.kind
    assert_equal({ turn_timeout: 1800, no_result_retries: 2, start_timeout: 60, settle_timeout: 120 }, wf.limits)
  end

  def test_default_edges_follow_declaration_order
    d = load(<<~RUBY)
      agent :dev, launch: "claude"
      workflow :fix do
        step :build, by: :dev, prompt: "a"
        step :polish, by: :dev, prompt: "b"
      end
    RUBY
    assert_equal "polish", d.workflow(:fix).step(:build).edges.first.target
    assert_equal "done", d.workflow(:fix).step(:polish).edges.first.target
  end

  def test_by_must_name_a_declared_agent
    assert_error(<<~RUBY, /\Aworkflow\.rb:4: step :build: by: :devv is not a declared agent/)
      agent :dev, launch: "claude"

      workflow :fix do
        step :build, by: :devv, prompt: "x"
      end
    RUBY
  end

  def test_unknown_step_option
    assert_error(<<~RUBY, /\Aworkflow\.rb:3: step :build: unknown option :requires/)
      agent :dev, launch: "claude"
      workflow :fix do
        step :build, by: :dev, prompt: "x", requires: :tests
      end
    RUBY
  end

  def test_unknown_agent_option
    assert_error(%(agent :dev, launch: "c", session: :fresh\nworkflow(:f) { step :b, by: :dev, prompt: "x" }),
                 /\Aworkflow\.rb:1: agent :dev: unknown option :session/)
  end

  def test_launch_is_required
    assert_error(%(\nagent :dev\n), /\Aworkflow\.rb:2: agent :dev: launch: is required/)
  end

  def test_launch_and_cwd_may_be_callables
    d = load(%(agent :dev, launch: -> { "claude" }, cwd: ->(ctx) { "/tmp" }\nworkflow(:f) { step :b, by: :dev, prompt: "x" }))
    assert_respond_to d.agent(:dev).launch, :call
  end

  def test_reserved_step_name
    assert_error(%(agent :dev, launch: "c"\nworkflow :f do\n  step :done, by: :dev, prompt: "x"\nend),
                 /\Aworkflow\.rb:3: step :done: the name "done" is reserved/)
  end

  def test_duplicate_step
    assert_error(%(agent :dev, launch: "c"\nworkflow :f do\n  step :b, by: :dev, prompt: "x"\n  step :b, by: :dev, prompt: "y"\nend),
                 /\Aworkflow\.rb:4: step :b is declared twice/)
  end

  def test_workflow_without_steps
    assert_error(%(agent :dev, launch: "c"\n\nworkflow :f do\nend), /\Aworkflow\.rb:3: workflow :f has no steps/)
  end

  def test_limits
    d = load(%(agent :dev, launch: "c"\nworkflow :f do\n  limits turn_timeout: 2.hours, no_result_retries: 0\n  step :b, by: :dev, prompt: "x", turn_timeout: 90.minutes\nend))
    wf = d.workflow(:f)
    assert_equal [7200, 0, 5400], [wf.limits[:turn_timeout], wf.limits[:no_result_retries], wf.step(:b).turn_timeout]
    assert wf.explicit_turn_timeout
    assert_error(%(agent :dev, launch: "c"\nworkflow :f do\n  limits poll: 3\nend), /\Aworkflow\.rb:3: limits: unknown option :poll/)
    assert_error(%(agent :dev, launch: "c"\nworkflow :f do\n  limits no_result_retries: -1\nend), /\Aworkflow\.rb:3: limits no_result_retries/)
  end

  def test_mux
    assert_equal :tmux, load(%(mux :tmux, session: "w"\n#{HELLO})).mux.kind
    assert_error(%(mux :screen\n#{HELLO}), /\Aworkflow\.rb:1: mux :screen is unknown/)
  end

  def test_prompt_via_arg_is_not_implemented
    assert_error(%(agent :dev, launch: "c", prompt_via: :arg), /\Aworkflow\.rb:1: .*prompt_via: :arg is not implemented/)
  end

  def test_ruby_errors_name_the_file
    assert_error("agent :dev, launch: \"c\"\nnonsense_call\n", /\Aworkflow\.rb: NameError/)
  end
end
