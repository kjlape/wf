# frozen_string_literal: true

require "test_helper"
require "open3"
require "rbconfig"

# Subprocesses the tests spawn see neither bundler's env (rake runs under
# bundle exec) nor the developer's git config.
class EnvHygieneTest < Minitest::Test
  def test_spawned_ruby_does_not_boot_bundler
    out, err, st = Open3.capture3(RbConfig.ruby, "-e", "print defined?(Bundler).inspect")
    assert st.success?, err
    assert_equal "nil", out
    %w[BUNDLE_GEMFILE BUNDLE_BIN_PATH BUNDLER_SETUP].each { |k| assert_nil ENV.fetch(k, nil), k }
  end

  def test_git_ignores_global_and_system_config
    assert_equal File::NULL, ENV.fetch("GIT_CONFIG_GLOBAL", nil)
    assert_equal "1", ENV.fetch("GIT_CONFIG_NOSYSTEM", nil)
    out, _err, _st = Open3.capture3("git", "config", "--global", "--list")
    assert_empty out
  end

  # The tests' commits need an identity, which no config gives them now.
  def test_git_can_commit_without_any_config
    Dir.mktmpdir do |dir|
      git = ->(*args) { Open3.capture3("git", "-C", dir, *args) }
      git.("init", "-q")
      _out, err, st = git.("commit", "-q", "--allow-empty", "-m", "x")
      assert st.success?, err
    end
  end

  # The daemon's real-time polls (a launch waiting for its child's
  # run.started, start waiting for the daemon to answer) look every 10 ms in
  # tests, here and in the daemon the wf-daemon-child fixture runs.
  def test_the_daemons_real_time_polls_are_short
    [Wf::Daemon::Children, Wf::Daemon::Command::Context].each do |k|
      assert_operator k.ancestors.index(FastPolls), :<, k.ancestors.index(k), k.name
    end
    child = File.expand_path("fixtures/wf-daemon-child", __dir__)
    out, err, st = Open3.capture3(RbConfig.ruby, "-r", File.expand_path("support/print_fast_polls", __dir__), child, "--version")
    assert st.success?, err
    assert_includes out, "fast polls: true"
  end
end
