# frozen_string_literal: true

require "test_helper"

# Load-time declarations: everything the runner must know before the
# workflow block runs. Errors name the workflow file and line. What happens
# inside a workflow block is checked when it runs (test/run_context_test.rb).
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
    assert_respond_to wf.block, :call
    assert_equal :agent, d.collaborator(:dev).kind
    assert_equal :herdr, d.mux.kind
  end

  def test_a_workflow_block_is_not_run_at_load_time
    d = load(<<~RUBY)
      agent :dev, launch: "claude"
      workflow :fix do
        raise "the block ran at load time"
      end
    RUBY
    assert d.workflow(:fix)
  end

  def test_a_workflow_declares_the_inputs_it_needs
    d = load(%(workflow(:update, inputs: [:pr, "base_ref"]) {}\nworkflow(:fix) {}))
    assert_equal %w[pr base_ref], d.workflow(:update).inputs
    assert_equal [], d.workflow(:fix).inputs
  end

  def test_declared_inputs_are_checked_at_load
    assert_error(%(workflow(:f, inputs: :pr) {}), /\Aworkflow\.rb:1: workflow :f: inputs: must be a list of names/)
    assert_error(%(workflow(:f, inputs: [:PR]) {}), /\Aworkflow\.rb:1: workflow :f: inputs: :PR is not a lower-case name/)
    assert_error(%(workflow(:f, inputs: [:pr, "pr"]) {}), /\Aworkflow\.rb:1: workflow :f: inputs: pr is declared twice/)
    assert_error(%(workflow(:f, input: [:pr]) {}), /\Aworkflow\.rb:1: workflow :f: unknown option :input/)
  end

  def test_a_workflow_may_describe_itself
    d = load(%(workflow(:update, description: "Update a dependency from a PR", inputs: [:pr]) {}\nworkflow(:fix) {}))
    assert_equal "Update a dependency from a PR", d.workflow(:update).description
    assert_nil d.workflow(:fix).description
  end

  def test_a_description_is_checked_at_load
    assert_error(%(workflow(:f, description: :x) {}), /\Aworkflow\.rb:1: workflow :f: description: must be a non-empty string, got :x/)
    assert_error(%(workflow(:f, description: " ") {}), /\Aworkflow\.rb:1: workflow :f: description: must be a non-empty string/)
    assert_error(%(workflow(:f, description: nil) {}), /description: must be a non-empty string, got nil/)
  end

  def test_wf_version_pins_the_wf_a_workflow_is_written_for
    assert_nil load(%(workflow(:f) {})).wf_version
    assert_equal "0.2.0", load(%(wf_version "0.2.0"\nworkflow(:f) {})).wf_version
    assert_equal Wf::VERSION, load(%(wf_version "#{Wf::VERSION}"\nworkflow(:f) {})).wf_version
  end

  def test_a_bad_or_newer_pin_is_refused_at_load
    assert_error(%(wf_version "0.2"\nwf_version "0.2"\nworkflow(:f) {}), /\Aworkflow\.rb:2: wf_version is declared twice/)
    assert_error(%(wf_version :latest\nworkflow(:f) {}), /\Aworkflow\.rb:1: wf_version must be a version string like "#{Wf::VERSION}"/)
    assert_error(%(wf_version "99.0.0"\nworkflow(:f) {}),
                 /\Aworkflow\.rb:1: wf_version "99\.0\.0": this is wf #{Regexp.escape(Wf::VERSION)}; install wf 99\.0\.0 or later/)
  end

  def test_the_pin_reads_without_running_the_workflow
    assert_equal "0.2.0", Wf::Migrate.pin(%(raise "never run"\nwf_version "0.2.0"\nworkflow(:f) {}))
    assert_nil Wf::Migrate.pin(%(workflow(:f) { wf_version "0.2.0" }))
    assert_nil Wf::Migrate.pin(%(workflow(:f) {}))
  end

  def test_workflow_needs_a_block_and_a_unique_name
    assert_error(%(agent :dev, launch: "c"\nworkflow :f), /\Aworkflow\.rb:2: workflow :f needs a block/)
    assert_error(%(workflow(:f) {}\nworkflow(:f) {}), /\Aworkflow\.rb:2: workflow :f is declared twice/)
    assert_error(%(agent :dev, launch: "c"\n), /\Aworkflow\.rb: no workflow is declared/)
  end

  def test_unknown_agent_option
    assert_error(%(agent :dev, launch: "c", session: :fresh\nworkflow(:f) {}),
                 /\Aworkflow\.rb:1: agent :dev: unknown option :session/)
  end

  def test_launch_is_required
    assert_error(%(\nagent :dev\n), /\Aworkflow\.rb:2: agent :dev: launch: is required/)
  end

  def test_launch_and_cwd_may_be_callables
    d = load(%(agent :dev, launch: -> { "claude" }, cwd: ->(ctx) { "/tmp" }\nworkflow(:f) {}))
    assert_respond_to d.agent(:dev).launch, :call
  end

  def test_human_owner
    d = load(%(human :owner\nworkflow(:f) {}))
    assert_equal :human, d.collaborator(:owner).kind
    assert d.human?
    refute load(HELLO).human?
    assert_error(%(human :alice\n), /\Aworkflow\.rb:1: human :alice: only human :owner is supported for now/)
    assert_error(%(human :owner, key: "x"\n), /\Aworkflow\.rb:1: human :owner: unknown option :key/)
  end

  def test_script_declarations
    d = load(%(script :tests, run: "bin/test"\nworkflow(:f) {}))
    s = d.collaborator(:tests)
    assert_equal [:script, "bin/test"], [s.kind, s.run]
    assert_error(%(script :tests\n), /\Aworkflow\.rb:1: script :tests: run: must be a command string or a callable/)
    assert_error(%(script :tests, run: "x", prompt: "y"\n), /\Aworkflow\.rb:1: script :tests: unknown option :prompt/)
  end

  def test_collaborator_names_are_one_namespace
    assert_error(%(agent :dev, launch: "c"\nscript :dev, run: "true"\n),
                 /\Aworkflow\.rb:2: script :dev: :dev is already declared \(agent, workflow\.rb:1\)/)
    assert_error(%(agent :dev, launch: "c"\nagent :dev, launch: "c"\n), /\Aworkflow\.rb:2: agent :dev: :dev is already declared/)
  end

  def test_mux
    assert_equal :tmux, load(%(mux :tmux\n#{HELLO})).mux.kind
    m = load(%(mux :tmux, socket: "work_2-b"\n#{HELLO})).mux
    assert_equal [:tmux, { socket: "work_2-b" }], [m.kind, m.options]
    assert_equal [:herdr, {}], load(%(mux :herdr\n#{HELLO})).mux.then { |x| [x.kind, x.options] }
    assert_error(%(mux :screen\n#{HELLO}), /\Aworkflow\.rb:1: mux :screen is unknown/)
    assert_error(%(mux :herdr, socket: "w"\n#{HELLO}), /\Aworkflow\.rb:1: mux :herdr: unknown option :socket/)
  end

  # tmux's socket: is a -L name and part of a file path, so only [A-Za-z0-9_-].
  def test_a_tmux_socket_is_a_plain_name
    ["a b", "", "../x", "a.b", :work, 1].each do |bad|
      assert_error(%(mux :tmux, socket: #{bad.inspect}\n#{HELLO}),
                   /\Aworkflow\.rb:1: mux :tmux: socket: must be a non-empty name of letters, digits, _ and -, got /)
    end
  end

  # Each run gets its own tmux session (cycle multiplexers, D17).
  def test_a_tmux_session_is_refused
    assert_error(%(mux :tmux, session: "x"\n#{HELLO}),
                 /\Aworkflow\.rb:1: mux :tmux: session: is gone; each run gets its own tmux session \(see wf-migrate\)\z/)
  end

  def test_prompt_via_arg_is_not_implemented
    assert_error(%(agent :dev, launch: "c", prompt_via: :arg), /\Aworkflow\.rb:1: .*prompt_via: :arg is not implemented/)
  end

  def test_ruby_errors_name_the_file
    assert_error("agent :dev, launch: \"c\"\nnonsense_call\n", /\Aworkflow\.rb: NameError/)
  end

  # The workflow and its helpers are evaluated with none of the loader's
  # locals in scope, so `project` is the DSL's (NO_PROJECT when none is
  # given), never nil, and names like source or key are the workflow's own.
  def test_the_workflow_sees_no_loader_locals
    d = load(%(worktree base: project.base || "HEAD"\n) +
             %(raise "leak" if defined?(source) || defined?(digest) || defined?(top)\n#{HELLO}))
    assert_equal "HEAD", d.worktree.base
  end

  def test_a_helper_sees_no_loader_locals
    info = Wf::ProjectInfo.new(name: "p", base: "trunk", checkout: "/c", dir: "/w")
    helper = %(worktree base: project.base\nraise "leak" if defined?(key) || defined?(from) || defined?(source)\n)
    d = Wf::DSL.load(%(require_relative "lib/ship"\n#{HELLO}), path: "workflow.rb", digest: "d", project: info,
                                                             helpers: { "lib/ship.rb" => helper })
    assert_equal "trunk", d.worktree.base
  end
end
