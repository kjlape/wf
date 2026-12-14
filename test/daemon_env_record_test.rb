# frozen_string_literal: true

require "test_helper"

# Agent env 02b: the daemon records the agent variables it was started with
# (values, 0600), start and restart name what changed from the last
# daemon's, restart starts the new one with the recorded values, and status
# lists them.
class DaemonEnvRecordTest < Minitest::Test
  Status = Struct.new(:success?)

  # A short prefix: a unix socket path is limited to 107 bytes.
  def with_env
    Dir.mktmpdir("wfd") do |dir|
      dir = File.realpath(dir)
      env = { "XDG_STATE_HOME" => File.join(dir, "s"), "XDG_CONFIG_HOME" => File.join(dir, "c"), "HOME" => dir,
              "PATH" => ENV.fetch("PATH"), "HERDR_BIN_PATH" => NO_HERDR }
      yield env, dir
    end
  end

  def config(env, text)
    path = Wf::Config.path(env)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, text)
  end

  def record(env) = Wf::Daemon::EnvRecord.new(Wf::Daemon::Paths.new(env))

  def wait_for(seconds = 10)
    deadline = Time.now + seconds
    until yield
      raise "timed out" if Time.now > deadline

      sleep 0.02
    end
  end

  def start_daemon(env)
    daemon = Wf::Daemon.new(env: env, out: StringIO.new, signals: [], herdr_up: ->(_env) { true })
    thread = Thread.new { daemon.run }
    wait_for { Wf::Daemon::Client.running?(env) }
    @started << [daemon, thread]
  end

  def setup = @started = []

  def teardown
    @started.each do |daemon, thread|
      daemon.stop
      thread.join(5)
    end
  end

  # --- the record ---

  def test_a_record_is_written_private_and_read_back
    with_env do |env|
      paths = Wf::Daemon::Paths.new(env).prepare!
      assert_equal File.join(paths.dir, "agent-env.json"), paths.agent_env
      assert_nil record(env).read

      record(env).write!(pid: 42, patterns: ["CLAUDE_CONFIG_DIR", "EXAMPLE_*"], env: { "EXAMPLE_TOKEN" => "t" })
      assert_equal 0o600, File.stat(paths.agent_env).mode & 0o777
      assert_equal({ "pid" => 42, "patterns" => ["CLAUDE_CONFIG_DIR", "EXAMPLE_*"], "env" => { "EXAMPLE_TOKEN" => "t" } },
                   record(env).read)
      File.write(paths.agent_env, "{")
      assert_nil record(env).read, "an unreadable record is no record"
    end
  end

  # 04b: a record whose env is not names to strings, or whose patterns are
  # not strings, is no record: restart would otherwise spawn with it, and
  # fail, after it had stopped the old daemon.
  def test_a_record_with_values_or_names_that_are_not_strings_is_no_record
    with_env do |env|
      paths = Wf::Daemon::Paths.new(env).prepare!
      [{ "env" => { "X" => 1 }, "patterns" => [] }, { "env" => { "X" => nil }, "patterns" => [] },
       { "env" => { "X" => ["a"] }, "patterns" => [] }, { "env" => {}, "patterns" => [1] },
       { "env" => [], "patterns" => [] }, []].each do |h|
        File.write(paths.agent_env, JSON.generate(h.is_a?(Hash) ? h.merge("pid" => 1) : h))
        assert_nil record(env).read, h.inspect
      end
    end
  end

  # 04b: wf's own and the mux's variables are dropped from a record as it is
  # read, so a restore never gives them back.
  def test_a_records_reserved_variables_are_dropped_as_it_is_read
    with_env do |env|
      Wf::Daemon::Paths.new(env).prepare!
      record(env).write!(pid: 42, patterns: %w[CLAUDE_CONFIG_DIR],
                         env: { "CLAUDE_CONFIG_DIR" => "/cfg", "WF_RUN" => "r", "PATH" => "/bin", "XDG_STATE_HOME" => "/s" })
      assert_equal({ "CLAUDE_CONFIG_DIR" => "/cfg" }, record(env).read["env"])
    end
  end

  def test_a_failed_write_leaves_no_temp_file
    with_env do |env|
      paths = Wf::Daemon::Paths.new(env).prepare!
      FileUtils.mkdir_p(paths.agent_env) # the rename onto a directory fails
      assert_raises(SystemCallError) { record(env).write!(pid: 1, patterns: [], env: {}) }
      assert_equal ["agent-env.json"], Dir.children(paths.dir).grep(/agent-env/)
    end
  end

  # 03: a record written before mux variables were reserved never gives
  # them back to a restart, start's comparison or status.
  def test_a_records_mux_variables_are_dropped_as_it_is_read
    with_env do |env|
      Wf::Daemon::Paths.new(env).prepare!
      record(env).write!(pid: 42, patterns: %w[CLAUDE_CONFIG_DIR TMUX*],
                         env: { "CLAUDE_CONFIG_DIR" => "/cfg", "TMUX" => "/x,1,0", "TMUX_PANE" => "%1" })
      assert_equal({ "CLAUDE_CONFIG_DIR" => "/cfg" }, record(env).read["env"])
      assert_equal "CLAUDE_CONFIG_DIR=/cfg, TMUX* none", Wf::Daemon::EnvRecord.summary(record(env).read)
    end
  end

  # 05: an entry naming only variables wf reserves shows as reserved, not
  # as unset or none; a glob that could match others still shows its matches.
  def test_status_shows_an_entry_naming_only_reserved_variables_as_reserved
    record = { "patterns" => %w[CLAUDE_CONFIG_DIR TMUX WF_* PATH XDG_* HERDR_* TMUX* EXAMPLE],
               "env" => { "CLAUDE_CONFIG_DIR" => "/cfg" } }
    assert_equal "CLAUDE_CONFIG_DIR=/cfg, TMUX reserved, WF_* reserved, PATH reserved, XDG_* reserved, " \
                 "HERDR_* reserved, TMUX* none, EXAMPLE unset", Wf::Daemon::EnvRecord.summary(record)
  end

  def test_what_changed_is_said_by_name_never_by_value
    lines = Wf::Daemon::EnvRecord.changes({ "CLAUDE_CONFIG_DIR" => "/secret-a", "B" => "1", "C" => "x" },
                                          { "B" => "2", "D" => "y" })
    assert_equal ["wf: the new daemon's B differs from the last daemon's",
                  "wf: the new daemon's C is unset (was set)",
                  "wf: the new daemon's CLAUDE_CONFIG_DIR is unset (was set); agents will use ~/.claude",
                  "wf: the new daemon's D is set (was unset)"], lines
    refute lines.join.include?("secret")
    assert_equal [], Wf::Daemon::EnvRecord.changes({ "B" => "1" }, { "B" => "1" })
  end

  # --- the daemon records its own at boot ---

  def test_the_daemon_records_the_whitelisted_variables_it_was_started_with
    with_env do |env|
      config(env, %([agents]\nenv = ["EXAMPLE_*"]\n))
      start_daemon(env.merge("CLAUDE_CONFIG_DIR" => "/cfg", "EXAMPLE_TOKEN" => "t", "OTHER" => "o"))
      assert_equal({ "pid" => Process.pid, "patterns" => ["CLAUDE_CONFIG_DIR", "EXAMPLE_*"],
                     "env" => { "CLAUDE_CONFIG_DIR" => "/cfg", "EXAMPLE_TOKEN" => "t" } }, record(env).read)
    end
  end

  # --- start and restart ---

  # wf daemon <args> with no unit installed: the detached daemon is one in
  # a thread, started with the environment start would have spawned it
  # with, kept in @spawned.
  def daemon(env, *args)
    out = StringIO.new
    err = StringIO.new
    run = ->(*argv) { argv.last == "show-environment" ? ["", "", Status.new(true)] : flunk("ran #{argv}") }
    spawn = lambda do |spawned, *argv, **|
      @spawned = spawned
      @spawned_argv = argv
      start_daemon(spawned)
    end
    code = Wf::Daemon::Command.new(env: env, cwd: env["HOME"], out: out, err: err, clock: fast_clock,
                                   bin_dir: Wf::CLI::BIN_DIR, run: run, spawn: spawn, wait: 5).call(args)
    [code, out.string, err.string]
  end

  def fast_clock = Wf::FakeClock.new.tap { |c| c.on_tick { sleep 0.01 } }

  def last_daemon(env, vars)
    Wf::Daemon::Paths.new(env).prepare!
    record(env).write!(pid: 1, patterns: ["CLAUDE_CONFIG_DIR"], env: vars)
  end

  KEPT = "wf: kept the last daemon's CLAUDE_CONFIG_DIR (this shell's differs; --fresh-env takes it)\n"

  def test_start_fresh_env_names_what_changed_from_the_last_daemons_record
    with_env do |env|
      last_daemon(env, { "CLAUDE_CONFIG_DIR" => "/cfg" })
      code, out, err = daemon(env, "start", "--fresh-env")
      assert_equal 0, code, err
      assert_equal "wf: the daemon is running (wf #{Wf::VERSION}, pid #{Process.pid})\n", out
      assert_equal "wf: the new daemon's CLAUDE_CONFIG_DIR is unset (was set); agents will use ~/.claude\n", err
      refute @spawned.key?("CLAUDE_CONFIG_DIR"), "--fresh-env uses the caller's environment"
      assert_equal({}, record(env).read["env"])
    end
  end

  # 04b (owner): start restores as restart does. A shell that lacks a
  # recorded variable is the case restoring is for, so nothing is said.
  def test_start_restores_the_last_daemons_values_into_a_shell_that_lacks_them
    with_env do |env|
      last_daemon(env, { "CLAUDE_CONFIG_DIR" => "/cfg" })
      code, _, err = daemon(env, "start")
      assert_equal 0, code, err
      assert_equal "", err
      assert_equal "/cfg", @spawned["CLAUDE_CONFIG_DIR"]
      assert_equal({ "CLAUDE_CONFIG_DIR" => "/cfg" }, record(env).read["env"])
    end
  end

  # 04b (owner): a recorded value kept over the shell's is named, never its
  # value; one the shell has the same says nothing.
  def test_start_names_each_recorded_value_it_keeps_over_the_shells
    with_env do |env|
      config(env, %([agents]\nenv = ["EXAMPLE_*"]\n))
      last_daemon(env, { "CLAUDE_CONFIG_DIR" => "/cfg", "EXAMPLE_USER" => "u" })
      code, _, err = daemon(env.merge("CLAUDE_CONFIG_DIR" => "/secret-elsewhere", "EXAMPLE_USER" => "u"), "start")
      assert_equal 0, code, err
      assert_equal KEPT, err
      assert_equal "/cfg", @spawned["CLAUDE_CONFIG_DIR"]
    end
  end

  # 04b (owner): a recorded variable the config's whitelist no longer
  # matches is not restored.
  def test_a_recorded_variable_no_longer_whitelisted_is_not_restored
    with_env do |env|
      Wf::Daemon::Paths.new(env).prepare!
      record(env).write!(pid: 1, patterns: %w[CLAUDE_CONFIG_DIR EXAMPLE_*],
                         env: { "CLAUDE_CONFIG_DIR" => "/cfg", "EXAMPLE_TOKEN" => "t" })
      code, _, err = daemon(env, "start")
      assert_equal 0, code, err
      refute @spawned.key?("EXAMPLE_TOKEN")
      assert_equal "/cfg", @spawned["CLAUDE_CONFIG_DIR"]
      assert_equal "wf: the new daemon's EXAMPLE_TOKEN is unset (was set)\n", err
    end
  end

  # 05 (owner): wf daemon run in the foreground restores as start does,
  # names what it keeps over the shell's, and --fresh-env opts out.
  def foreground(env, *args)
    err = StringIO.new
    thread = Thread.new do
      Wf::Daemon::Command.new(env: env, cwd: env["HOME"], out: StringIO.new, err: err, clock: Wf::Clock.new,
                              bin_dir: Wf::CLI::BIN_DIR, run: ->(*) { ["", "", Status.new(false)] }).call(["run", *args])
    end
    wait_for { Wf::Daemon::Client.running?(env) || !thread.alive? }
    Wf::Daemon::Client.request(env, { "op" => "stop", "id" => "s-1", "why" => "test" })
    assert_equal 0, thread.value, err.string
    err.string
  end

  def test_run_in_the_foreground_restores_the_last_daemons_values
    with_env do |env|
      config(env, %([agents]\nenv = ["EXAMPLE_*"]\n))
      last_daemon(env, { "CLAUDE_CONFIG_DIR" => "/cfg", "EXAMPLE_TOKEN" => "t" })
      err = foreground(env.merge("CLAUDE_CONFIG_DIR" => "/elsewhere"))
      assert_includes err, KEPT
      assert_equal({ "CLAUDE_CONFIG_DIR" => "/cfg", "EXAMPLE_TOKEN" => "t" }, record(env).read["env"])
    end
  end

  def test_run_in_the_foreground_with_fresh_env_takes_this_shells
    with_env do |env|
      last_daemon(env, { "CLAUDE_CONFIG_DIR" => "/cfg" })
      err = foreground(env.merge("CLAUDE_CONFIG_DIR" => "/elsewhere"), "--fresh-env")
      refute_includes err, "kept"
      assert_equal({ "CLAUDE_CONFIG_DIR" => "/elsewhere" }, record(env).read["env"])
    end
  end

  # start has restored already: the daemon it detaches takes the env it is
  # given, so start --fresh-env is not undone by the daemon's own restore.
  def test_start_detaches_the_daemon_with_fresh_env
    with_env do |env|
      daemon(env.merge("CLAUDE_CONFIG_DIR" => "/cfg"), "start")
      assert_equal %w[daemon run --fresh-env], @spawned_argv.last(3)
    end
  end

  # 05: a config that can't be read keeps the last daemon's whitelist, so
  # start restores all it recorded and the new record keeps them.
  def test_a_config_it_cannot_read_keeps_the_last_daemons_whitelist
    with_env do |env|
      Wf::Daemon::Paths.new(env).prepare!
      record(env).write!(pid: 1, patterns: %w[CLAUDE_CONFIG_DIR EXAMPLE_*],
                         env: { "CLAUDE_CONFIG_DIR" => "/cfg", "EXAMPLE_TOKEN" => "t" })
      config(env, "[agents]\nenv = [\"*\"]\n")
      code, _, err = daemon(env, "start")
      assert_equal 0, code, err
      assert_equal "", err
      assert_equal "t", @spawned["EXAMPLE_TOKEN"]
      assert_equal({ "pid" => Process.pid, "patterns" => %w[CLAUDE_CONFIG_DIR EXAMPLE_*],
                     "env" => { "CLAUDE_CONFIG_DIR" => "/cfg", "EXAMPLE_TOKEN" => "t" } }, record(env).read)
    end
  end

  def test_start_usage_names_fresh_env
    with_env do |env|
      code, _, err = daemon(env, "start", "--bogus")
      assert_equal 64, code
      assert_equal "usage: wf daemon start [--fresh-env]\n", err
    end
  end

  def test_start_says_nothing_when_nothing_changed_or_there_was_no_record
    with_env do |env|
      env = env.merge("CLAUDE_CONFIG_DIR" => "/cfg")
      _, _, err = daemon(env, "start")
      assert_equal "", err
      daemon, thread = @started.pop
      daemon.stop
      thread.join(5)
      _, _, err = daemon(env, "start")
      assert_equal "", err
    end
  end

  # 05: with no record to compare (the first daemon, or one from before
  # Agent env), a new daemon without CLAUDE_CONFIG_DIR is still said.
  UNSET = "wf: the new daemon's CLAUDE_CONFIG_DIR is unset; agents will use ~/.claude\n"

  def test_start_without_a_record_says_when_the_new_daemon_lacks_claude_config_dir
    with_env do |env|
      code, _, err = daemon(env, "start")
      assert_equal 0, code, err
      assert_equal UNSET, err
    end
  end

  def test_restart_without_a_record_says_when_the_new_daemon_lacks_claude_config_dir
    with_env do |env|
      code, _, err = daemon(env, "restart")
      assert_equal 0, code, err
      assert_equal "wf: no record of the last daemon's agent variables; the new daemon gets this shell's\n#{UNSET}", err
    end
  end

  # The repro: a restart from a shell without CLAUDE_CONFIG_DIR left agents
  # logged out.
  def test_restart_from_a_shell_that_lacks_a_recorded_variable_gives_the_new_daemon_its_value
    with_env do |env|
      last_daemon(env, { "CLAUDE_CONFIG_DIR" => "/cfg" })
      code, _, err = daemon(env, "restart")
      assert_equal 0, code, err
      assert_equal "", err
      assert_equal "/cfg", @spawned["CLAUDE_CONFIG_DIR"]
      assert_equal({ "CLAUDE_CONFIG_DIR" => "/cfg" }, record(env).read["env"])
    end
  end

  def test_restart_starts_the_new_daemon_with_the_recorded_values
    with_env do |env|
      last_daemon(env, { "CLAUDE_CONFIG_DIR" => "/cfg" })
      code, out, err = daemon(env.merge("CLAUDE_CONFIG_DIR" => "/elsewhere"), "restart")
      assert_equal 0, code, err
      assert_equal KEPT, err
      assert_match(/^wf: the daemon is on wf /, out)
      assert_equal "/cfg", @spawned["CLAUDE_CONFIG_DIR"]
      assert_equal({ "CLAUDE_CONFIG_DIR" => "/cfg" }, record(env).read["env"])
    end
  end

  def test_restart_fresh_env_uses_the_callers_and_says_what_changed
    with_env do |env|
      last_daemon(env, { "CLAUDE_CONFIG_DIR" => "/cfg" })
      code, _, err = daemon(env, "restart", "--fresh-env")
      assert_equal 0, code, err
      assert_equal "wf: the new daemon's CLAUDE_CONFIG_DIR is unset (was set); agents will use ~/.claude\n", err
      refute @spawned.key?("CLAUDE_CONFIG_DIR")
    end
  end

  def test_restart_without_a_record_uses_the_callers_and_says_so
    with_env do |env|
      code, _, err = daemon(env.merge("CLAUDE_CONFIG_DIR" => "/cfg"), "restart")
      assert_equal 0, code, err
      assert_equal "wf: no record of the last daemon's agent variables; the new daemon gets this shell's\n", err
      assert_equal "/cfg", @spawned["CLAUDE_CONFIG_DIR"]
    end
  end

  # 04b: a corrupt record is read (and refused) before the stop, so the
  # new daemon still starts, with this shell's.
  def test_restart_with_a_corrupt_record_starts_the_new_daemon_with_the_callers
    with_env do |env|
      Wf::Daemon::Paths.new(env).prepare!
      File.write(Wf::Daemon::Paths.new(env).agent_env, %({"pid":1,"patterns":[],"env":{"CLAUDE_CONFIG_DIR":1}}\n))
      code, _, err = daemon(env.merge("CLAUDE_CONFIG_DIR" => "/cfg"), "restart")
      assert_equal 0, code, err
      assert_equal "wf: no record of the last daemon's agent variables; the new daemon gets this shell's\n", err
      assert_equal "/cfg", @spawned["CLAUDE_CONFIG_DIR"]
    end
  end

  # Under the user unit the daemon gets the unit's environment, which
  # neither restart nor this shell changes: what changed is said, and how
  # to change it.
  def under_unit(env, *args)
    unit = File.join(env["HOME"], ".config", "systemd", "user", "wf-daemon.service")
    FileUtils.mkdir_p(File.dirname(unit))
    File.write(unit, "[Service]\n")
    run = lambda do |*argv|
      start_daemon(env) if argv.include?("start")
      ["", "", Status.new(true)]
    end
    err = StringIO.new
    code = Wf::Daemon::Command.new(env: env, cwd: env["HOME"], out: StringIO.new, err: err, clock: fast_clock,
                                   bin_dir: Wf::CLI::BIN_DIR, run: run, spawn: ->(*) { flunk("spawned") },
                                   wait: 5).call(args)
    assert_equal 0, code, err.string
    err.string
  end

  UNIT_SETS = "wf: the daemon's unit sets its agent variables; wf daemon install --fresh-env sets them from this shell\n"

  def test_under_the_unit_restart_says_what_changed_and_that_install_sets_them
    with_env do |env|
      last_daemon(env, { "CLAUDE_CONFIG_DIR" => "/cfg" })
      assert_equal "wf: the new daemon's CLAUDE_CONFIG_DIR is unset (was set); agents will use ~/.claude\n#{UNIT_SETS}",
                   under_unit(env, "restart")
    end
  end

  # 05: under the unit --fresh-env changes nothing, which is said once.
  UNIT_FRESH = "wf: --fresh-env changes nothing under the daemon's unit; " \
               "wf daemon install --fresh-env gives it this shell's agent variables\n"

  def test_under_the_unit_start_and_restart_fresh_env_point_to_install
    with_env do |env|
      env = env.merge("CLAUDE_CONFIG_DIR" => "/cfg")
      last_daemon(env, { "CLAUDE_CONFIG_DIR" => "/cfg" })
      assert_equal UNIT_FRESH, under_unit(env, "restart", "--fresh-env")
      daemon, thread = @started.pop
      daemon.stop
      thread.join(5)
      assert_equal UNIT_FRESH, under_unit(env, "start", "--fresh-env")
    end
  end

  def test_restart_usage_names_fresh_env
    with_env do |env|
      code, _, err = daemon(env, "restart", "--bogus")
      assert_equal 64, code
      assert_includes err, "[--fresh-env]"
    end
  end

  # --- status ---

  def status(env)
    out = StringIO.new
    Wf::CLI.start(%w[daemon status], env: env, cwd: env["HOME"], out: out, err: StringIO.new, clock: Wf::Clock.new)
    out.string[/^agents .*$/]
  end

  def test_status_lists_the_agent_variables_with_only_claude_config_dirs_value
    with_env do |env|
      config(env, %([agents]\nenv = ["EXAMPLE_TOKEN", "MISSING", "EXAMPLE_*", "NONE_*"]\n))
      start_daemon(env.merge("CLAUDE_CONFIG_DIR" => "/cfg", "EXAMPLE_TOKEN" => "secret", "EXAMPLE_USER" => "u"))
      assert_equal "agents    CLAUDE_CONFIG_DIR=/cfg, EXAMPLE_TOKEN set, MISSING unset, EXAMPLE_USER set, NONE_* none",
                   status(env)
    end
  end

  def test_status_says_claude_config_dir_is_unset
    with_env do |env|
      start_daemon(env)
      assert_equal "agents    CLAUDE_CONFIG_DIR unset", status(env)
    end
  end

  def test_status_of_a_daemon_that_recorded_nothing_says_so
    with_env do |env|
      start_daemon(env)
      record(env).write!(pid: 1, patterns: [], env: {})
      assert_equal "agents    not recorded (wf daemon restart records them)", status(env)
    end
  end

  def test_a_config_it_cannot_read_still_records_claude_config_dir
    with_env do |env|
      config(env, "[agents]\nenv = [\"*\"]\n")
      start_daemon(env.merge("CLAUDE_CONFIG_DIR" => "/cfg", "EXAMPLE_TOKEN" => "t"))
      assert_equal({ "CLAUDE_CONFIG_DIR" => "/cfg" }, record(env).read["env"])
    end
  end
end
