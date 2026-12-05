# frozen_string_literal: true

require "test_helper"

# Daemon 03: the user config reads a [daemon] section with stop_timeout, and
# still refuses anything it does not read, by line.
class ConfigTest < Minitest::Test
  include WfTestHelpers

  def env_for(tmp) = { "XDG_CONFIG_HOME" => File.join(tmp, "config"), "HOME" => tmp }

  def load(text)
    with_tmp do |tmp|
      path = File.join(tmp, "config", "wf", "config.toml")
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, text)
      yield Wf::Config.load(env_for(tmp)), tmp
    end
  end

  def refused(text)
    load(text) { flunk "expected #{text.inspect} to be refused" }
  rescue Wf::Config::Error => e
    e.message
  end

  def test_a_daemon_section_after_top_level_keys_reads_both
    load(%(workflow_repos = ["~/flows"]\n\n[ daemon ] # the service\nstop_timeout = "15m" # a comment\n)) do |c, tmp|
      assert_equal [File.join(tmp, "flows")], c.workflow_repos
      assert_equal 900, c.daemon_stop_timeout
    end
  end

  def test_none_and_absent_mean_no_limit
    load(%([daemon]\nstop_timeout = "none"\n)) { |c| assert_nil c.daemon_stop_timeout }
    load(%([daemon]\n)) { |c| assert_nil c.daemon_stop_timeout }
    load(%(workflow_repos = ["a"]\n)) { |c| assert_nil c.daemon_stop_timeout }
    with_tmp { |tmp| assert_nil Wf::Config.load(env_for(tmp)).daemon_stop_timeout }
  end

  def test_hours_and_seconds
    load(%([daemon]\nstop_timeout = "2h"\n)) { |c| assert_equal 7200, c.daemon_stop_timeout }
    load(%([daemon]\nstop_timeout = "90s"\n)) { |c| assert_equal 90, c.daemon_stop_timeout }
  end

  def test_a_bad_duration_is_refused_by_line
    msg = %(stop_timeout must be "none" or a duration like "15m")
    assert_match(/config\.toml:3: #{Regexp.escape(msg)}\z/, refused(%(workflow_repos = []\n[daemon]\nstop_timeout = "15 minutes"\n)))
    assert_match(/config\.toml:2: #{Regexp.escape(msg)}\z/, refused(%([daemon]\nstop_timeout = "0m"\n)))
    assert_match(/config\.toml:2: not read/, refused(%([daemon]\nstop_timeout = 15\n)))
  end

  def test_an_unknown_section_is_refused_by_line
    assert_match(/\Awf: .*config\.toml:1: unknown section \[daemond\] \(known: daemon\)\z/, refused(%([daemond]\nstop_timeout = "1m"\n)))
  end

  def test_an_unknown_key_names_its_sections_known_keys
    assert_match(/config\.toml:2: unknown key workflow_repos in \[daemon\] \(known: stop_timeout\)\z/,
                 refused(%([daemon]\nworkflow_repos = ["a"]\n)))
    assert_match(/config\.toml:1: unknown key stop_timeout \(known: workflow_repos\)\z/, refused(%(stop_timeout = "1m"\n)))
  end

  def test_a_repeated_section_is_refused_by_line
    assert_match(/config\.toml:3: \[daemon\] appears twice/, refused(%([daemon]\nstop_timeout = "1m"\n[daemon]\n)))
  end

  def test_duration_on_its_own
    assert_equal 900, Wf::Config.duration("15m")
    assert_equal 1, Wf::Config.duration("1s")
    assert_equal 3600, Wf::Config.duration("1h")
    assert_nil Wf::Config.duration("none")
    ["15", "15 m", "0s", "-1m", "1d", "1.5h", "", " 15m", "NONE", "15M"].each do |bad|
      err = assert_raises(Wf::Config::Error, bad.inspect) { Wf::Config.duration(bad) }
      assert_equal %(must be "none" or a duration like "15m"), err.message
    end
  end
end
