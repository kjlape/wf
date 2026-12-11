# frozen_string_literal: true

require "test_helper"

# Agent env 02a: each agent launch passes the whitelisted variables
# (Config#agent_env) from the runner's environment explicitly, under wf's own.
class AgentEnvLaunchTest < Minitest::Test
  include WfTestHelpers

  RUNNER_ENV = { "PATH" => "/usr/bin", "CLAUDE_CONFIG_DIR" => "/cfg", "EXAMPLE_TOKEN" => "it's x",
                 "EXAMPLE_EMPTY" => "", "OTHER" => "no", "WF_BASE" => "outer" }.freeze

  def launched_env(env: RUNNER_ENV, **opts)
    with_tmp do |dir|
      definition, = trusted_definition(dir)
      clock = Wf::FakeClock.new
      post = lambda do |e, exit_name, text|
        Wf::WritePath.new(env: e, clock: clock).call(["step.reported", "exit=#{exit_name}", text], out: StringIO.new, err: StringIO.new)
      end
      adapter = Wf::Adapters::Fake.new({ "on_prompt" => [[{ "post" => { "exit" => "done", "text" => "ok" } }]] },
                                       clock: clock, post: post)
      store = Wf::Store.new(File.join(dir, ".wf"), clock: clock)
      runner = Wf::Runner.new(store: store, definition: definition, workflow: definition.workflow(:fix), adapter: adapter,
                              clock: clock, invocation_dir: dir, wf_bin_dir: "/wf", env: env, log: StringIO.new, **opts)
      assert_equal 0, store.claim_run(Wf::SequenceIds.new(["r-1"])) { |id| runner.start("go", run: id) }
      return adapter.launches.first[:env]
    end
  end

  def test_an_agent_gets_the_whitelisted_variables_and_no_others
    env = launched_env(agent_env: %w[CLAUDE_CONFIG_DIR EXAMPLE_*])
    assert_equal "/cfg", env["CLAUDE_CONFIG_DIR"]
    assert_equal "it's x", env["EXAMPLE_TOKEN"]
    assert_equal "", env["EXAMPLE_EMPTY"], "set empty is passed as set"
    refute env.key?("OTHER")
  end

  def test_claude_config_dir_goes_without_a_whitelist
    assert_equal "/cfg", launched_env["CLAUDE_CONFIG_DIR"]
  end

  def test_wfs_own_variables_win_over_the_whitelist
    env = launched_env(agent_env: %w[PATH WF_* CLAUDE_CONFIG_DIR])
    assert_equal "/wf:/usr/bin", env["PATH"]
    assert_equal "r-1", env["WF_RUN"]
    refute env.key?("WF_BASE"), "an enclosing run's WF_BASE is never passed on"
  end

  def test_a_variable_the_runner_lacks_is_left_to_the_mux
    refute launched_env(env: { "PATH" => "/usr/bin" }).key?("CLAUDE_CONFIG_DIR")
  end
end
