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

  def test_a_config_it_cannot_read_still_records_claude_config_dir
    with_env do |env|
      config(env, "[agents]\nenv = [\"*\"]\n")
      start_daemon(env.merge("CLAUDE_CONFIG_DIR" => "/cfg", "EXAMPLE_TOKEN" => "t"))
      assert_equal({ "CLAUDE_CONFIG_DIR" => "/cfg" }, record(env).read["env"])
    end
  end
end
