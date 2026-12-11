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
                   "WF_WORKTREE" => "/w", "WF_BASE" => "abc", "WF_DAEMON_RUN" => "r-old", "WF_EXPECT_DIGEST" => "d",
                   "WF_WAITING_RUN" => "w", "KEEP" => "1" }
    spawner = Wf::Daemon::Spawner.new(env: daemon_env, wf_argv: ["wf"])
    env = spawner.child_env({ "PATH" => "/usr/bin", "HERDR_ENV" => "1" }, root: "/a/.wf")
    assert_equal({ "PATH" => "/usr/bin", "HOME" => "/h", "KEEP" => "1", "HERDR_ENV" => "1", "WF_STATE_DIR" => "/a/.wf" },
                 env)
    assert_includes Wf::Daemon::ENV_KEYS, "WF_BIN_DIR"
    assert_includes Wf::Daemon::ENV_KEYS, "HERDR_WORKSPACE_ID"
    assert_includes Wf::Daemon::ENV_KEYS, "XDG_STATE_HOME"
  end

  # A daemon started from a herdr pane, or an agent's or a script's command,
  # holds that caller's context; a request from elsewhere sends none of it,
  # so the child must not inherit it: its agents would open their tabs in
  # the starter's workspace.
  def test_the_child_env_drops_the_starters_pane_and_run_context
    daemon_env = { "PATH" => "/bin", "HERDR_ENV" => "1", "HERDR_WORKSPACE_ID" => "w-a", "HERDR_PANE_ID" => "p-a",
                   "HERDR_TAB_ID" => "t-a", "HERDR_SOCKET_PATH" => "/run/herdr.sock", "HERDR_BIN_PATH" => "/opt/herdr",
                   "WF_PROJECT" => "a", "WF_BASE_BRANCH" => "main", "WF_CHECKOUT" => "/a", "WF_WORKFLOW_DIR" => "/f/a" }
    spawner = Wf::Daemon::Spawner.new(env: daemon_env, wf_argv: ["wf"])
    assert_equal({ "PATH" => "/usr/bin", "HERDR_SOCKET_PATH" => "/run/herdr.sock", "HERDR_BIN_PATH" => "/opt/herdr",
                   "WF_STATE_DIR" => "/b/.wf" },
                 spawner.child_env({ "PATH" => "/usr/bin" }, root: "/b/.wf"))
    from_pane = { "HERDR_ENV" => "1", "HERDR_WORKSPACE_ID" => "w-b" }
    assert_equal from_pane, spawner.child_env(from_pane, root: "/b/.wf").slice("HERDR_ENV", "HERDR_WORKSPACE_ID", "HERDR_PANE_ID")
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

  # How wf run and wf resume tell they are the daemon's child, not in the
  # owner's terminal (cycle detach 07).
  def test_a_spawned_child_is_marked_as_the_daemons
    with_tmp do |tmp|
      log = File.join(tmp, "k.log")
      spawner = Wf::Daemon::Spawner.new(env: { "PATH" => ENV.fetch("PATH"), Wf::Daemon::CHILD_MARK => "0" },
                                        wf_argv: ["sh", "-c", "echo \"$#{Wf::Daemon::CHILD_MARK}\""])
      pid = spawner.spawn([], dir: tmp, env: {}, root: "/a/.wf", log: log)
      Process.wait2(pid)
      assert_equal "1\n", File.read(log)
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

  # A spawner whose first child waits for <tmp>/gate and whose spawn waits
  # for the test's go; any later child refuses at once (exit 1), as a
  # second `wf resume` of a run another holds would.
  class GatedSpawner < Wf::Daemon::Spawner
    attr_reader :pids, :spawning

    def initialize(gate, **)
      super(**)
      @gate = gate
      @pids = []
      @spawning = Queue.new
      @go = Queue.new
    end

    def go! = @go.push(true)

    def spawn(_argv_tail, dir:, env:, root:, log:)
      FileUtils.mkdir_p(File.dirname(log))
      script = @pids.empty? ? "until [ -e '#{@gate}' ]; do sleep 0.01; done" : "echo 'wf: run is live'; exit 1"
      if @pids.empty?
        @spawning.push(true)
        @go.pop
      end
      pid = Process.spawn({ "PATH" => ENV.fetch("PATH") }, "sh", "-c", script, chdir: dir, pgroup: true,
                                                                                in: File::NULL, out: [log, "a"], err: [:child, :out])
      @pids << pid
      pid
    end
  end

  OpsDaemon = Struct.new(:children)

  # Two resumes of one run at once (the TUI's y while recovery resumes it):
  # the second asks while the first is spawning, is refused without a
  # child of its own, and the first's entry stays.
  def test_a_second_resume_of_a_run_in_flight_is_refused_and_leaves_the_first_ones_entry
    with_tmp do |tmp|
      daemon = FakeDaemon.new(Wf::Daemon::Paths.new({ "XDG_STATE_HOME" => File.join(tmp, "s") }),
                              { "PATH" => ENV.fetch("PATH") }, ["wf"], Wf::Clock.new)
      gate = File.join(tmp, "gate")
      spawner = GatedSpawner.new(gate, env: daemon.env, wf_argv: daemon.wf_argv)
      children = Wf::Daemon::Children.new(daemon, spawner: spawner)
      ops = OpsDaemon.new(children)
      root = File.join(tmp, ".wf")
      request = { "root" => root, "dir" => tmp, "run" => "r-0001" }
      key = children.registry.key(root, "r-0001")
      resume = Wf::Daemon::Server::OPS["resume"]

      first = Thread.new { resume.call(ops, request) }
      spawner.spawning.pop # the first is in its spawn
      second = Thread.new { resume.call(ops, request) }
      Thread.pass until second.status == "sleep" || !second.alive? # waits on the first
      spawner.go!
      answer = second.value
      assert_equal false, answer["ok"]
      assert_equal "wf: run r-0001 is already being resumed by the daemon", answer["error"]
      assert_equal 1, spawner.pids.size, "the second spawned no child"
      assert_equal spawner.pids.first, children.registry.get(key)&.fetch("pid"), "the first's entry stays"

      children.reap
      assert_equal spawner.pids.first, children.registry.get(key)&.fetch("pid")
      FileUtils.touch(gate)
      assert_equal true, first.value["refused"]
      assert_nil children.registry.get(key), "the first's own refusal puts the registry back"
    ensure
      FileUtils.touch(gate) if gate
      first&.join(10)
      second&.join(10)
      spawner&.pids&.each do |pid|
        Process.kill("KILL", -pid)
      rescue Errno::ESRCH, Errno::EPERM
        nil
      end
    end
  end

  # A spawner whose first spawn raises what Process.spawn raises for a bad
  # env value (TypeError); later ones refuse at once, as a child would.
  class RaisingSpawner < Wf::Daemon::Spawner
    attr_reader :pids

    def initialize(**)
      super
      @pids = []
      @raised = false
    end

    def spawn(_argv_tail, dir:, env:, root:, log:)
      unless @raised
        @raised = true
        raise TypeError, "no implicit conversion of Integer into String"
      end
      FileUtils.mkdir_p(File.dirname(log))
      pid = Process.spawn({ "PATH" => ENV.fetch("PATH") }, "sh", "-c", "echo 'wf: run is live'; exit 1",
                          chdir: dir, pgroup: true, in: File::NULL, out: [log, "a"], err: [:child, :out])
      @pids << pid
      pid
    end
  end

  # Any error from the spawn, not only a SystemCallError, puts the registry
  # back and ends the launch, so a later resume of the run is not refused
  # as already being resumed.
  def test_a_spawn_that_raises_anything_leaves_no_launch_and_no_entry
    with_tmp do |tmp|
      daemon = FakeDaemon.new(Wf::Daemon::Paths.new({ "XDG_STATE_HOME" => File.join(tmp, "s") }),
                              { "PATH" => ENV.fetch("PATH") }, ["wf"], Wf::Clock.new)
      spawner = RaisingSpawner.new(env: daemon.env, wf_argv: daemon.wf_argv)
      children = Wf::Daemon::Children.new(daemon, spawner: spawner)
      root = File.join(tmp, ".wf")
      key = children.registry.key(root, "r-0001")
      previous = children.entry(run: "r-0001", root: root, dir: tmp, workflow: "fix", env: {}).merge("pid" => 999_999)
      children.registry.put(previous)
      e = children.entry(run: "r-0001", root: root, dir: tmp, workflow: "fix", env: {})

      assert_raises(TypeError) { children.launch(e, ["resume", "r-0001"], env: {}, keep_previous: true) }
      assert_equal 999_999, children.registry.get(key)&.fetch("pid"), "the entry from before is put back"

      answer = children.launch(e, ["resume", "r-0001"], env: {}, keep_previous: true)
      assert_equal [false, true, "wf: run is live"], answer.values_at("ok", "refused", "error"),
                   "the next resume spawns its own child"
    ensure
      spawner&.pids&.each do |pid|
        Process.kill("KILL", -pid)
      rescue Errno::ESRCH, Errno::EPERM
        nil
      end
    end
  end

  # A request's env must be names to strings: anything else is refused at
  # the op, before an entry is written or a child spawned.
  def test_a_request_env_that_is_not_strings_is_refused_before_anything_is_written
    with_tmp do |tmp|
      daemon = FakeDaemon.new(Wf::Daemon::Paths.new({ "XDG_STATE_HOME" => File.join(tmp, "s") }),
                              { "PATH" => ENV.fetch("PATH") }, ["wf"], Wf::Clock.new)
      ops = OpsDaemon.new(Wf::Daemon::Children.new(daemon))
      root = File.join(tmp, ".wf")
      [{ "PATH" => 5 }, "PATH=/bin", [["PATH", "/bin"]]].each do |env|
        resume = Wf::Daemon::Server::OPS["resume"].call(ops, { "root" => root, "dir" => tmp, "run" => "r-0001",
                                                               "env" => env })
        assert_equal [false, "resume: env must be an object of strings"], resume.values_at("ok", "error")
        start = Wf::Daemon::Server::OPS["start"].call(ops, { "root" => root, "dir" => tmp, "workflow" => "fix",
                                                             "request" => "go", "env" => env })
        assert_equal [false, "start: env must be an object of strings"], start.values_at("ok", "error")
      end
      assert_equal [], ops.children.registry.all
    end
  end

  # Inputs that are not names to strings are refused before the run's id
  # is reserved, so no held run is left behind for `wf daemon status`.
  def test_a_start_with_malformed_inputs_leaves_no_held_run
    with_tmp do |tmp|
      daemon = FakeDaemon.new(Wf::Daemon::Paths.new({ "XDG_STATE_HOME" => File.join(tmp, "s") }),
                              { "PATH" => ENV.fetch("PATH") }, ["wf"], Wf::Clock.new)
      ops = OpsDaemon.new(Wf::Daemon::Children.new(daemon))
      request = { "root" => File.join(tmp, ".wf"), "dir" => tmp, "workflow" => "fix", "request" => "go" }
      ["x", ["id=1"], { "id" => 5 }].each do |inputs|
        answer = Wf::Daemon::Server::OPS["start"].call(ops, request.merge("inputs" => inputs))
        assert_equal [false, "start: inputs must be an object of strings"], answer.values_at("ok", "error")
      end
      assert_equal [], ops.children.registry.all
    end
  end

  # A spawner that raises from anywhere the launch can reach before its
  # entry is written (here the log's directory cannot be made).
  def test_a_start_whose_launch_raises_releases_its_reservation
    with_tmp do |tmp|
      daemon = FakeDaemon.new(Wf::Daemon::Paths.new({ "XDG_STATE_HOME" => File.join(tmp, "s") }),
                              { "PATH" => ENV.fetch("PATH") }, ["wf"], Wf::Clock.new)
      children = Wf::Daemon::Children.new(daemon)
      def children.launch(*, **) = raise(Wf::Store::Error, "unreadable log")
      ops = OpsDaemon.new(children)
      request = { "root" => File.join(tmp, ".wf"), "dir" => tmp, "workflow" => "fix", "request" => "go" }
      assert_raises(Wf::Store::Error) { Wf::Daemon::Server::OPS["start"].call(ops, request) }
      assert_equal [], children.registry.all
    end
  end

  # Whether pid is gone or a zombie (killed, its new parent yet to wait
  # for it) within a second.
  def dead?(pid)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 1
    loop do
      return true if File.read("/proc/#{pid}/stat").split(") ").last.start_with?("Z")
      return false if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      sleep 0.02
    end
  rescue Errno::ENOENT, Errno::ESRCH
    true
  end

  # A run.started from another process (a wf resume in a terminal that took
  # the run first) is not the launch's: only its own child's pid is.
  def test_a_run_started_by_another_process_is_not_the_launchs
    with_tmp do |tmp|
      root = File.join(tmp, ".wf")
      go = File.join(tmp, "go")
      script = "until [ -f #{go} ]; do sleep 0.02; done; echo 'run r-0001 is live: its runner is still running'; exit 1"
      daemon = FakeDaemon.new(Wf::Daemon::Paths.new({ "XDG_STATE_HOME" => File.join(tmp, "s") }),
                              { "PATH" => ENV.fetch("PATH") }, ["sh", "-c", script, "sh"], Wf::Clock.new)
      children = Wf::Daemon::Children.new(daemon)
      Wf::Store.new(root, clock: Wf::Clock.new)
               .append("r-0001", type: "run.started", author: "runner", payload: { "pid" => Process.pid })
      e = children.entry(run: "r-0001", root: root, dir: tmp, workflow: "fix", env: {})
      store = children.store(root)
      children.define_singleton_method(:sleep) do |seconds|
        unless File.exist?(go)
          store.append("r-0001", type: "run.started", author: "runner", payload: { "cause" => "resume", "pid" => Process.pid })
          File.write(go, "")
        end
        super(seconds)
      end
      answer = children.launch(e, ["resume", "r-0001"], env: {}, keep_previous: true)
      assert_equal [false, "run r-0001 is live: its runner is still running"], answer.values_at("ok", "error")
    end
  end

  # A launch with no run.started in time stops its child's whole group
  # (TERM, then KILL for what ignores it) and puts the registry back, so
  # "did not start" stays true: nothing starts the run later.
  def test_a_launch_that_does_not_start_in_time_stops_its_child_and_puts_the_registry_back
    with_tmp do |tmp|
      pids = File.join(tmp, "pids")
      # The child and a grandchild that ignores TERM, both in the child's group.
      script = "sh -c 'trap \"\" TERM; echo $$ >> #{pids}; while :; do sleep 0.05; done' & " \
               "echo $$ >> #{pids}; while :; do sleep 0.05; done"
      daemon = FakeDaemon.new(Wf::Daemon::Paths.new({ "XDG_STATE_HOME" => File.join(tmp, "s") }),
                              { "PATH" => ENV.fetch("PATH") }, ["sh", "-c", script, "sh"], Wf::Clock.new)
      children = Wf::Daemon::Children.new(daemon, wait: 0.25, grace: 0.1)
      root = File.join(tmp, ".wf")
      key = children.registry.key(root, "r-0001")
      previous = children.entry(run: "r-0001", root: root, dir: tmp, workflow: "fix", env: {}).merge("pid" => 999_999)
      children.registry.put(previous)
      e = children.entry(run: "r-0001", root: root, dir: tmp, workflow: "fix", env: {})

      answer = children.launch(e, ["resume", "r-0001"], env: {}, keep_previous: true)
      assert_equal false, answer["ok"]
      assert_nil answer["refused"], "not the run's refusal"
      assert_equal "wf: run r-0001 did not start within 0.25 s and was stopped; see #{e["log"]}", answer["error"]
      assert_equal 999_999, children.registry.get(key)&.fetch("pid"), "the entry from before is put back"
      assert_equal 0, children.count, "the child was waited for"
      started = File.read(pids).split.map(&:to_i)
      assert_equal 2, started.size
      started.each { |pid| assert dead?(pid), "pid #{pid} is gone" }
    ensure
      File.exist?(pids.to_s) && File.read(pids).split.map(&:to_i).each do |pid|
        Process.kill("KILL", pid)
      rescue Errno::ESRCH, Errno::EPERM
        nil
      end
    end
  end
end
