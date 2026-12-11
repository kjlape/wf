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

  # A file a hook can't go by must be this error, whatever is wrong with it.
  def test_a_file_that_is_not_utf_8_has_an_odd_escape_or_cannot_be_read_is_refused
    assert_match(/config.toml: not UTF-8\z/, refused("# gr\xFC\xDFe\n"))
    assert_match(/config.toml:2: not read/, refused(%([hooks.github]\nadapter = "wf\\q"\n)))
    with_tmp do |tmp|
      FileUtils.mkdir_p(File.join(tmp, "config", "wf", "config.toml"))
      error = assert_raises(Wf::Config::Error) { Wf::Config.load(env_for(tmp)) }
      assert_match(/\Awf: .*config.toml: Is a directory/, error.message)
    end
  end

  # As under systemd without LANG.
  def test_a_value_is_read_as_utf_8_whatever_the_locale
    load(%([hooks.fizzy]\nadapter = "wf-hook-fizzy"\nwhitelist = ["größe@example.com"]\nboard = "Anfragen 👍" # für später\n)) do |_, tmp|
      script = 'hook, = Wf::Config.load(ENV.to_h).hooks; print JSON.generate([hook.whitelist, hook.settings])'
      out, err, status = Open3.capture3(env_for(tmp).merge("LC_ALL" => "C"), RbConfig.ruby, "-I", File.expand_path("../lib", __dir__),
                                        "-rwf", "-e", script)
      assert status.success?, err
      assert_equal [["größe@example.com"], { "board" => "Anfragen 👍" }], JSON.parse(out.force_encoding("UTF-8"))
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
    assert_match(/\Awf: .*config\.toml:1: unknown section \[daemond\] \(known: daemon, agents, hooks\.<name>\)\z/,
                 refused(%([daemond]\nstop_timeout = "1m"\n)))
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

  # Inbox hooks 01: [hooks.<name>] tables, one level of sub-table with quoted
  # keys; adapter and whitelist are wf's, the rest is the adapter's settings.
  HOOKS = <<~TOML
    workflow_repos = ["~/flows"]

    [daemon]
    stop_timeout = "15m"

    [hooks.github]
    adapter = "wf-hook-github" # on PATH, else bundled
    whitelist = ["octocat"]
    default_repo = "example/inbox"
    labels = ["wf", "extra"]

    [hooks.github.repos]
    "acme/storefront" = "example/inbox"
    plain_key = "example/other"

    [ hooks . fizzy ]
    adapter = "wf-hook-fizzy"
    whitelist = ["owner@example.com", "other@example.com"]
    board = "Agent questions"
  TOML

  def test_hook_tables_are_read_in_file_order
    load(HOOKS) do |c, tmp|
      assert_equal [File.join(tmp, "flows")], c.workflow_repos
      assert_equal 900, c.daemon_stop_timeout
      github, fizzy = c.hooks
      assert_equal 2, c.hooks.size
      assert_equal Wf::Hooks::Hook.new(name: "github", adapter: "wf-hook-github", whitelist: ["octocat"],
                                       settings: { "default_repo" => "example/inbox", "labels" => %w[wf extra],
                                                   "repos" => { "acme/storefront" => "example/inbox",
                                                                "plain_key" => "example/other" } }),
                   github
      assert_equal "fizzy", fizzy.name
      assert_equal %w[owner@example.com other@example.com], fizzy.whitelist
      assert_equal({ "board" => "Agent questions" }, fizzy.settings)
    end
  end

  def test_no_hooks_is_an_empty_list
    load(%([daemon]\nstop_timeout = "1m"\n)) { |c| assert_equal [], c.hooks }
    with_tmp { |tmp| assert_equal [], Wf::Config.load(env_for(tmp)).hooks }
  end

  def test_a_hook_without_adapter_or_whitelist_is_refused_naming_its_header
    assert_match(/config\.toml:2: \[hooks\.github\] has no adapter\z/,
                 refused(%(# hooks\n[hooks.github]\nwhitelist = ["octocat"]\n[hooks.github.repos]\n"a/b" = "c/d"\n)))
    assert_match(/config\.toml:1: \[hooks\.github\] has no whitelist\z/,
                 refused(%([hooks.github]\nadapter = "wf-hook-github"\n[daemon]\n)))
  end

  def test_an_empty_or_malformed_whitelist_or_adapter_is_refused_by_line
    assert_match(/config\.toml:3: whitelist must be a non-empty list of strings\z/,
                 refused(%([hooks.github]\nadapter = "a"\nwhitelist = []\n)))
    assert_match(/config\.toml:3: whitelist must be a non-empty list of strings\z/,
                 refused(%([hooks.github]\nadapter = "a"\nwhitelist = "octocat"\n)))
    assert_match(/config\.toml:2: adapter must be a string\z/, refused(%([hooks.github]\nadapter = ["a"]\nwhitelist = ["o"]\n)))
    assert_match(/config\.toml:2: adapter must be a string\z/, refused(%([hooks.github]\nadapter = ""\nwhitelist = ["o"]\n)))
  end

  def test_hooks_alone_is_refused_by_line
    assert_match(/config\.toml:1: \[hooks\] needs a name: \[hooks\.<name>\]\z/, refused(%([hooks]\nadapter = "a"\n)))
  end

  def test_a_bad_hook_name_is_refused_by_line
    assert_match(/config\.toml:1: hook name GitHub must match \[a-z\]\[a-z0-9_-\]\*\z/,
                 refused(%([hooks.GitHub]\nadapter = "a"\nwhitelist = ["o"]\n)))
  end

  def test_a_sub_table_of_an_unknown_hook_is_refused_by_line
    assert_match(/config\.toml:4: \[hooks\.gitlab\.repos\] is under no \[hooks\.gitlab\] above it\z/,
                 refused(%([hooks.github]\nadapter = "a"\nwhitelist = ["o"]\n[hooks.gitlab.repos]\n)))
  end

  def test_a_sub_sub_table_is_refused_by_line
    assert_match(/config\.toml:4: \[hooks\.github\.repos\.more\] nests too deep \(one level under a hook\)\z/,
                 refused(%([hooks.github]\nadapter = "a"\nwhitelist = ["o"]\n[hooks.github.repos.more]\n)))
    assert_match(/config\.toml:1: unknown section \[daemon\.x\]/, refused(%([daemon.x]\n)))
  end

  def test_a_quoted_key_outside_a_hooks_sub_table_is_refused_by_line
    assert_match(/config\.toml:3: a quoted key is read only in a hook's sub-table, such as \[hooks\.<name>\.repos\]\z/,
                 refused(%([hooks.github]\nadapter = "a"\n"x/y" = "z"\nwhitelist = ["o"]\n)))
    assert_match(/config\.toml:1: a quoted key/, refused(%("workflow_repos" = []\n)))
    assert_match(/config\.toml:2: a quoted key/, refused(%([daemon]\n"stop_timeout" = "1m"\n)))
  end

  def test_a_sub_table_holds_only_strings
    assert_match(/config\.toml:5: a hook's sub-table holds only strings\z/,
                 refused(%([hooks.github]\nadapter = "a"\nwhitelist = ["o"]\n[hooks.github.repos]\n"a/b" = ["c"]\n)))
  end

  def test_a_repeated_hook_or_sub_table_or_key_is_refused_by_line
    hook = %([hooks.github]\nadapter = "a"\nwhitelist = ["o"]\n)
    assert_match(/config\.toml:4: \[hooks\.github\] appears twice\z/, refused(hook + %([hooks.github]\n)))
    assert_match(/config\.toml:6: \[hooks\.github\.repos\] appears twice\z/,
                 refused(hook + %([hooks.github.repos]\n"a" = "b"\n[hooks.github.repos]\n)))
    assert_match(/config\.toml:5: \[hooks\.github\.repos\] appears twice\z/,
                 refused(hook + %(repos = "x"\n[hooks.github.repos]\n)))
    assert_match(/config\.toml:4: \[hooks\.github\.whitelist\]: adapter and whitelist are wf's keys, not tables\z/,
                 refused(hook + %([hooks.github.whitelist]\n)))
  end

  # Trust and step hooks 02: sends, the kinds of thing a hook sends.
  def test_a_hook_sends_questions_unless_it_says
    load(%([hooks.github]\nadapter = "a"\nwhitelist = ["o"]\n)) { |c| assert_equal %w[questions], c.hooks.first.sends }
    assert_equal %w[questions], Wf::Hooks::Hook.new(name: "github").sends
  end

  def test_sends_names_what_a_hook_sends_and_is_not_passed_to_the_adapter
    load(%([hooks.github]\nadapter = "a"\nwhitelist = ["o"]\nsends = ["questions", "steps"]\ndefault_repo = "example/inbox"\n)) do |c|
      assert_equal %w[questions steps], c.hooks.first.sends
      assert_equal({ "default_repo" => "example/inbox" }, c.hooks.first.settings)
    end
    load(%([hooks.github]\nsends = ["steps"]\nadapter = "a"\nwhitelist = ["o"]\n)) { |c| assert_equal %w[steps], c.hooks.first.sends }
  end

  # Trust and step hooks 08.
  def test_sends_may_name_trust
    load(%([hooks.github]\nadapter = "a"\nwhitelist = ["o"]\nsends = ["trust"]\n)) { |c| assert_equal %w[trust], c.hooks.first.sends }
  end

  def test_sends_with_an_unknown_word_a_repeat_or_nothing_is_refused_naming_the_line
    hook = %([hooks.github]\nadapter = "a"\nwhitelist = ["o"]\n)
    assert_match(/\Awf: .*config\.toml:4: sends: unknown "stpes" \(known: questions, steps, trust\)\z/,
                 refused(hook + %(sends = ["questions", "stpes"]\n)))
    assert_match(/config\.toml:4: sends: unknown "Trust" \(known: questions, steps, trust\)\z/, refused(hook + %(sends = ["Trust"]\n)))
    assert_match(/config\.toml:4: sends: "steps" appears twice\z/, refused(hook + %(sends = ["steps", "questions", "steps"]\n)))
    assert_match(/config\.toml:4: sends must be a non-empty list of strings\z/, refused(hook + %(sends = []\n)))
    assert_match(/config\.toml:4: sends must be a non-empty list of strings\z/, refused(hook + %(sends = "steps"\n)))
    assert_match(/config\.toml:4: \[hooks\.github\.sends\]: sends is wf's key, not a table\z/, refused(hook + %([hooks.github.sends]\n)))
  end

  # Agent env 01: [agents] env, the whitelist of variables agents need.
  # CLAUDE_CONFIG_DIR always goes to agents (owner); env adds to it.
  def test_agents_env_adds_names_and_globs_to_claude_config_dir
    load(%([agents]\nenv = ["EXAMPLE_*", "OTHER"] # for every agent\n)) do |c|
      assert_equal %w[CLAUDE_CONFIG_DIR EXAMPLE_* OTHER], c.agent_env
    end
    load(%([agents]\nenv = ["EXAMPLE_*", "CLAUDE_CONFIG_DIR"]\n)) { |c| assert_equal %w[CLAUDE_CONFIG_DIR EXAMPLE_*], c.agent_env }
    load(%([agents]\nenv = []\n)) { |c| assert_equal %w[CLAUDE_CONFIG_DIR], c.agent_env }
  end

  def test_no_agents_env_is_claude_config_dir_alone
    assert_equal %w[CLAUDE_CONFIG_DIR], Wf::AgentEnv::ALWAYS
    load(%([agents]\n)) { |c| assert_equal %w[CLAUDE_CONFIG_DIR], c.agent_env }
    with_tmp { |tmp| assert_equal %w[CLAUDE_CONFIG_DIR], Wf::Config.load(env_for(tmp)).agent_env }
  end

  def test_a_bad_agents_env_is_refused_by_line
    rule = "must be a list of variable names, each may have * (any run of characters)"
    assert_match(/\Awf: .*config\.toml:3: env: "A-B" #{Regexp.escape(rule)}\z/,
                 refused(%(# agents\n[agents]\nenv = ["OK", "A-B"]\n)))
    assert_match(/config\.toml:2: env: "\*" #{Regexp.escape(rule)}\z/, refused(%([agents]\nenv = ["*"]\n)))
    assert_match(/config\.toml:2: env #{Regexp.escape(rule)}\z/, refused(%([agents]\nenv = "CLAUDE_CONFIG_DIR"\n)))
    assert_match(/config\.toml:2: unknown key envs in \[agents\] \(known: env\)\z/, refused(%([agents]\nenvs = []\n)))
  end
end
