# frozen_string_literal: true

require "test_helper"

# Cycle daemon 05: the runs the daemon holds, one JSON file each under
# <d>/held/ (D2), and how a child is spawned (D1).
class DaemonRegistryTest < Minitest::Test
  include WfTestHelpers

  def entry(root, run) = { "run" => run, "root" => root, "dir" => "/src/app", "project" => "app",
                           "workflow" => "fix", "env" => {}, "since" => "2026-12-05T08:00:00Z", "pid" => nil,
                           "log" => "/x.log" }

  def test_the_key_is_the_roots_note_prefix_and_the_run
    with_tmp do |tmp|
      registry = Wf::Daemon::Registry.new(File.join(tmp, "held"))
      key = registry.key("/src/app/.wf", "r-c41a")
      assert_equal "#{Digest::SHA256.hexdigest("/src/app/.wf")[0, 16]}-r-c41a", key
    end
  end

  def test_put_update_delete_and_all
    with_tmp do |tmp|
      dir = File.join(tmp, "held")
      registry = Wf::Daemon::Registry.new(dir)
      assert_equal [], registry.all
      key = registry.put(entry("/a/.wf", "r-0001"))
      registry.put(entry("/b/.wf", "r-0002"))
      assert File.exist?(File.join(dir, "#{key}.json"))
      assert_equal 0o700, File.stat(dir).mode & 0o777

      registry.update(key, pid: 4242)
      assert_equal 4242, registry.get(key)["pid"]
      assert_equal %w[r-0001 r-0002], registry.all.map { |e| e["run"] }.sort
      assert_equal key, registry.all.find { |e| e["run"] == "r-0001" }["key"]

      registry.delete(key)
      assert_nil registry.get(key)
      assert_equal %w[r-0002], registry.all.map { |e| e["run"] }
      registry.delete(key) # twice is fine
      assert_empty Dir.children(dir).grep(/tmp/), "writes are tmp + rename"
    end
  end

  def test_the_child_env_drops_agent_only_variables_and_takes_the_request_subset
    daemon_env = { "PATH" => "/bin", "HOME" => "/h", "WF_ROLE" => "dev", "WF_RUN" => "r-1", "WF_STEP" => "s",
                   "WF_WORKTREE" => "/w", "WF_BASE" => "abc", "WF_DAEMON_RUN" => "r-old", "KEEP" => "1" }
    spawner = Wf::Daemon::Spawner.new(env: daemon_env, wf_argv: ["wf"])
    env = spawner.child_env({ "PATH" => "/usr/bin", "HERDR_ENV" => "1" }, root: "/a/.wf")
    assert_equal({ "PATH" => "/usr/bin", "HOME" => "/h", "KEEP" => "1", "HERDR_ENV" => "1", "WF_STATE_DIR" => "/a/.wf" },
                 env)
    assert_includes Wf::Daemon::ENV_KEYS, "WF_BIN_DIR"
    assert_includes Wf::Daemon::ENV_KEYS, "HERDR_WORKSPACE_ID"
    assert_includes Wf::Daemon::ENV_KEYS, "XDG_STATE_HOME"
  end

  def test_a_spawned_child_runs_in_dir_in_its_own_group_appending_to_the_log
    with_tmp do |tmp|
      log = File.join(tmp, "logs", "k.log")
      spawner = Wf::Daemon::Spawner.new(env: { "PATH" => ENV.fetch("PATH") },
                                        wf_argv: ["sh", "-c", 'echo "$1 $(pwd) $WF_STATE_DIR"; echo oops >&2; ' \
                                                                  'echo "$$ $(cut -d" " -f5 /proc/$$/stat)"', "sh"])
      File.write(File.join(tmp, "x"), "") # a dir that is not the test's cwd
      FileUtils.mkdir_p(File.dirname(log))
      File.write(log, "before\n")
      pid = spawner.spawn(["hello"], dir: tmp, env: {}, root: "/a/.wf", log: log)
      _, status = Process.wait2(pid)
      assert status.success?
      lines = File.read(log).lines
      assert_equal "before\nhello #{tmp} /a/.wf\noops\n", lines[0, 3].join
      assert_equal "#{pid} #{pid}\n", lines[3], "the child leads its own process group"
    end
  end

  # A daemon stand-in for Children: its paths, env, child command and clock.
  FakeDaemon = Struct.new(:paths, :env, :wf_argv, :clock)

  def launch_failing(tmp, script, log_before: nil)
    daemon = FakeDaemon.new(Wf::Daemon::Paths.new({ "XDG_STATE_HOME" => File.join(tmp, "s") }),
                            { "PATH" => ENV.fetch("PATH") }, ["sh", "-c", script, "sh"], Wf::Clock.new)
    children = Wf::Daemon::Children.new(daemon)
    e = children.entry(run: "r-0001", root: File.join(tmp, ".wf"), dir: tmp, workflow: "fix", env: {})
    if log_before
      FileUtils.mkdir_p(File.dirname(e["log"]))
      File.write(e["log"], log_before)
    end
    children.launch(e, ["run"], env: {})
  end

  def test_a_refusal_ending_in_usage_is_answered_with_the_line_that_says_why
    with_tmp do |tmp|
      answer = launch_failing(tmp, "echo 'wf: workflow :ticket needs --input id=<value>'; " \
                                   "echo 'usage: wf run <workflow> [--input name=value]... <request>'; exit 64")
      assert_equal [false, "wf: workflow :ticket needs --input id=<value>"], answer.values_at("ok", "error")
    end
  end

  def test_a_refusal_is_read_from_this_childs_output_only
    with_tmp do |tmp|
      answer = launch_failing(tmp, "exit 1", log_before: "wf: an earlier child's line\n")
      assert_equal [false, "wf: the run's process exited before it started"], answer.values_at("ok", "error")
    end
  end
end
