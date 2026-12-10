# frozen_string_literal: true

require "test_helper"
require "support/acceptance"

# Cycle daemon 09: `wf daemon stop` pauses every live run on the machine, then
# the daemon stops (pitch section 4; overview D3, D5, D6, D12). Every test
# keeps its state under a temp XDG_STATE_HOME; the runs it stops are this
# test's own processes.
class DaemonStopTest < Minitest::Test
  include WfTestHelpers

  # A short prefix: a unix socket path is limited to 107 bytes.
  def with_env
    Dir.mktmpdir("wfd") do |dir|
      dir = File.realpath(dir)
      env = { "XDG_STATE_HOME" => File.join(dir, "s"), "XDG_CONFIG_HOME" => File.join(dir, "c"), "HOME" => dir,
              "PATH" => ENV.fetch("PATH") }
      yield env, dir
    end
  end

  # A daemon in a thread; children: how many children it says it still has
  # (a number or a lambda), in place of 05's count of its spawned children.
  def start_daemon(env, children: nil)
    daemon = Wf::Daemon.new(env: env, out: StringIO.new, signals: [])
    held = children
    daemon.children.define_singleton_method(:count) { held.is_a?(Proc) ? held.call : held } if held
    thread = Thread.new { daemon.run }
    wait_for { Wf::Daemon::Client.running?(env) }
    [daemon, thread]
  end

  # What the last child's exit sends: SIGCHLD wakes the loop (ChildWake),
  # which then finds no child left.
  def child_exited = Process.kill("CHLD", Process.pid)

  def stop_daemon(daemon, thread)
    daemon&.stop
    thread&.join(5)
  end

  def request(env, req) = Wf::Daemon::Client.request(env, req, timeout: 5)

  def wait_for(seconds = 10)
    deadline = Time.now + seconds
    until yield
      raise "timed out" if Time.now > deadline

      sleep 0.02
    end
  end

  # `wf daemon <args>`. No subcommand here calls systemctl: one that does
  # fails the test rather than reach the machine's user manager.
  def daemon_wf(env, *args, clock: fast_clock(listed: listed(env)))
    out = StringIO.new
    err = StringIO.new
    code = Wf::Daemon::Command.new(env: env, cwd: Dir.tmpdir, out: out, err: err, clock: clock,
                                   bin_dir: Wf::CLI::BIN_DIR, run: ->(*argv) { flunk("ran #{argv}") }).call(args)
    [code, out.string, err.string]
  end

  FIXTURE = File.expand_path("fixtures/wf-terminal-run", __dir__)

  # Written at a stop's first poll, once it has read the live runs; a
  # terminal run (the fixture) sees the stop request only after.
  def listed(env) = File.join(env["HOME"], "listed")

  FLOW = <<~RUBY
    human :owner
    script :work, run: 'until [ -f "$STOP_FILE" ]; do sleep 0.05; done'
    script :long, run: "sleep 60"
    script :after, run: "true"

    workflow :script do
      step :work, by: :work
      step :then, by: :after
    end

    workflow :owner do
      step :approve, by: :owner, prompt: "Ship it?", exits: [:approve, :changes]
    end

    workflow :long do
      step :sleep, by: :long
      step :then, by: :after
    end
  RUBY

  # A project (origin acme/storefront) whose workflow lives in a workflows
  # repository; yields its checkout. config: more lines for config.toml.
  def project(env, dir, config: "")
    repo = File.join(dir, "storefront")
    FileUtils.mkdir_p(repo)
    git = ->(*args) { Open3.capture3(AcceptanceRun::GIT_ENV, "git", "-C", repo, *args).last.success? or raise }
    git.call("init", "--quiet", "--initial-branch=main")
    File.write(File.join(repo, "README"), "hi\n")
    git.call("add", "-A")
    git.call("commit", "--quiet", "-m", "init")
    git.call("remote", "add", "origin", "git@github.com:acme/storefront.git")
    flows = File.join(dir, "flows")
    FileUtils.mkdir_p(File.join(flows, "acme", "storefront"))
    File.write(File.join(flows, "acme", "storefront", "workflow.rb"), FLOW)
    FileUtils.mkdir_p(File.join(env["XDG_CONFIG_HOME"], "wf"))
    File.write(File.join(env["XDG_CONFIG_HOME"], "wf", "config.toml"), %(workflow_repos = ["#{flows}"]\n#{config}))
    Wf::Trust.from_env(env).trust!(Wf::Loader.digest(FLOW))
    Wf::OwnerKey.init!(Wf::OwnerKey.dir(env))
    repo
  end

  def store_for(env, repo) = Wf::Store.new(Wf::Project.resolve(cwd: repo, env: env).state_root, clock: Wf::FakeClock.new)

  # A terminal `wf run <workflow>` in its own process (and group); returns
  # [pid, run] once the run's log has `until`.
  def terminal_run(env, repo, workflow, until_type)
    store = store_for(env, repo)
    before = store.runs
    pid = Process.spawn(env.merge("STOP_FILE" => Wf::Daemon::Paths.new(env).stop, "WF_TEST_LISTED" => listed(env)),
                        RbConfig.ruby, FIXTURE, repo,
                        "run", workflow, "go", pgroup: true, out: File::NULL, err: File.join(repo, "#{workflow}.err"))
    @pids << pid
    run = nil
    wait_for do
      raise "wf run #{workflow} exited: #{File.read(File.join(repo, "#{workflow}.err"))}" if Process.wait(pid, Process::WNOHANG)

      run ||= (store.runs - before).find { |r| File.exist?(store.events_path(r)) }
      run && store.events(run).any? { |e| e["type"] == until_type }
    end
    [pid, run]
  end

  def setup = @pids = []

  # Every run this test started, with the script groups it started: the
  # runner is stopped first, so it starts no script while its children are
  # read.
  def teardown
    @pids.each do |pid|
      Process.kill("STOP", -pid)
      Wf::Daemon::Kill.children(pid, "/proc").each do |child|
        Process.kill("KILL", -child)
      rescue Errno::ESRCH
        nil
      end
      Process.kill("KILL", -pid)
    rescue Errno::ESRCH
      nil
    ensure
      begin
        Process.wait(pid)
      rescue Errno::ECHILD
        nil
      end
    end
  end

  def exit_code(pid)
    _, status = Process.wait2(pid)
    @pids.delete(pid)
    status.exitstatus
  end

  # A clock that never sleeps for long: each second it sleeps is 20 ms
  # (a poll of the stop's, POLL), at least 5 ms (a poll for a killed runner's
  # lock, 0.05 s), so the runs it watches get a moment between polls.
  # listed: a file it writes as it first sleeps.
  def fast_clock(listed: nil)
    Wf::FakeClock.new.tap do |c|
      c.define_singleton_method(:sleep) do |seconds|
        FileUtils.touch(listed) if listed
        super(seconds)
        Kernel.sleep([seconds * 0.02, 0.005].max)
      end
    end
  end

  def types(events) = events.map { |e| e["type"] }
  def paused(events) = events.reverse.find { |e| e["type"] == "run.paused" }&.fetch("payload")

  # --- the daemon's side: the stop op ---

  def test_the_stop_op_stops_a_daemon_with_no_children
    with_env do |env|
      daemon, thread = start_daemon(env)
      answer = request(env, { "op" => "stop", "id" => "s-0001", "why" => "kernel update" })
      assert_equal({ "ok" => true, "held" => 0 }, answer)
      assert_equal 0, thread.join(5)&.value
      refute Wf::Daemon.lock_held?(Wf::Daemon::Paths.new(env).lock)
    ensure
      stop_daemon(daemon, thread)
    end
  end

  def test_while_stopping_the_daemon_refuses_new_work_and_says_so_until_its_children_end
    with_env do |env|
      children = 1
      daemon, thread = start_daemon(env, children: -> { children })
      assert request(env, { "op" => "stop", "id" => "s-0001", "why" => "kernel update" })["ok"]

      status = request(env, { "op" => "status" })
      assert_equal({ "id" => "s-0001", "why" => "kernel update" }, status["stopping"])
      %w[start resume].each do |op|
        assert_equal({ "ok" => false, "error" => "the daemon is stopping (kernel update)" }, request(env, { "op" => op }))
      end
      code, out, = daemon_wf(env, "status")
      assert_equal 0, code
      assert_equal "daemon    stopping (kernel update) (wf #{Wf::VERSION}, pid #{Process.pid})", out.lines.first.chomp
      assert thread.alive?

      children = 0
      child_exited
      assert_equal 0, thread.join(5)&.value
    ensure
      stop_daemon(daemon, thread)
    end
  end

  # A stop's wake byte is read, so the loop goes on ticking once a TICK
  # rather than at once on every pass while a child finishes its step.
  def test_while_stopping_the_loop_ticks_at_its_normal_rate
    with_env do |env|
      daemon, thread = start_daemon(env, children: 1)
      ticks = 0
      daemon.children.define_singleton_method(:reap) { ticks += 1 }
      daemon.request_stop(id: "s-0001", why: "kernel update")
      started = ticks
      sleep 0.2
      assert_operator ticks - started, :<=, 3, "the loop spun: #{ticks - started} ticks in 0.2 s"
    ensure
      stop_daemon(daemon, thread)
    end
  end

  # A start during a stop leaves the request, so the runs still see it and
  # the stop can end; it says why it starts nothing.
  def test_start_while_the_daemon_is_stopping_refuses_and_leaves_the_request
    with_env do |env|
      children = 1
      daemon, thread = start_daemon(env, children: -> { children })
      stop = Wf::Daemon::Stopping.begin(env, why: "kernel update", clock: fast_clock)
      assert stop.daemon["ok"]

      code, out, err = daemon_wf(env, "start")
      assert_equal [1, ""], [code, out]
      assert_equal "wf: the daemon is stopping (kernel update); wait for wf daemon stop to finish, " \
                   "or wf daemon stop --now\n", err
      assert_equal stop.request[:id], Wf::Daemon::StopFlag.new(env).request&.fetch(:id)

      children = 0
      child_exited
      assert_equal 0, thread.join(5)&.value
    ensure
      stop_daemon(daemon, thread)
    end
  end

  # With no daemon, a stop still waiting on runs is under way all the same: a
  # start then would clear the request and the runs would never pause.
  def test_start_while_a_stop_waits_on_runs_without_a_daemon_refuses_and_leaves_the_request
    with_env do |env, dir|
      repo = project(env, dir)
      store = store_for(env, repo)
      Wf::Projects.new(env).note(Wf::Project.resolve(cwd: repo, env: env))
      waiter = nil
      store.hold_run("r-0001") do
        store.append("r-0001", type: "workflow.bound", author: "runner", payload: { "workflow" => "long" })
        store.append("r-0001", type: "run.started", author: "runner", payload: {})
        stop = Wf::Daemon::Stopping.begin(env, why: "kernel update", clock: fast_clock)
        assert_nil stop.daemon
        out = StringIO.new
        waiter = Thread.new { stop.wait(timeout: nil, out: out) }
        wait_for { out.string.include?("waiting on") }

        code, start_out, err = daemon_wf(env, "start")
        assert_equal [1, ""], [code, start_out]
        assert_equal "wf: wf is stopping (kernel update); wait for wf daemon stop to finish, " \
                     "or wf daemon stop --now\n", err
        assert_equal stop.request[:id], Wf::Daemon::StopFlag.new(env).request&.fetch(:id)
      end
      assert waiter.join(10), "the stop did not end once its run did"
    ensure
      waiter&.kill
      # A start that was not refused spawned a daemon: it has no child, so
      # the stop op ends it.
      request(env, { "op" => "stop", "id" => "s-0000", "why" => nil }) if env && Wf::Daemon::Client.running?(env)
    end
  end

  # A run live when the request is written may see it and pause before the
  # stop gets to wait: it is still one of the runs the stop paused.
  def test_a_run_that_pauses_between_the_request_and_the_wait_is_counted
    with_env do |env, dir|
      repo = project(env, dir)
      store = store_for(env, repo)
      Wf::Projects.new(env).note(Wf::Project.resolve(cwd: repo, env: env))
      stop = nil
      store.hold_run("r-0001") do
        store.append("r-0001", type: "workflow.bound", author: "runner", payload: { "workflow" => "long" })
        store.append("r-0001", type: "run.started", author: "runner", payload: {})
        store.append("r-0001", type: "step.entered", author: "runner", payload: { "from" => nil, "to" => "sleep" })
        stop = Wf::Daemon::Stopping.begin(env, why: "kernel update", clock: fast_clock)
        store.append("r-0001", type: "run.paused", author: "runner",
                               payload: { "by" => "owner", "why" => "kernel update", "stop" => stop.request[:id] })
      end
      out = StringIO.new
      assert_equal 0, stop.wait(timeout: nil, out: out)
      lines = out.string.lines.map(&:chomp)
      assert_equal "wf: pausing 1 run; no new steps will start", lines.first
      assert_includes lines, "  r-0001@acme/storefront   long   paused (after sleep)"
      assert_equal "wf: 1 run paused; the daemon was not running. wf daemon start, then wf daemon resume --all",
                   lines.last
    ensure
      stop&.release
    end
  end

  # A stop is under way from the moment it writes its request: a start
  # before it gets to wait on runs must not clear the request either, or no
  # run pauses and a stop with no timeout waits forever.
  def test_start_between_a_stops_request_and_its_wait_refuses_and_leaves_the_request
    with_env do |env|
      stop = Wf::Daemon::Stopping.begin(env, why: "kernel update", clock: fast_clock)
      assert_nil stop.daemon

      code, out, err = daemon_wf(env, "start")
      assert_equal [1, ""], [code, out]
      assert_equal "wf: wf is stopping (kernel update); wait for wf daemon stop to finish, " \
                   "or wf daemon stop --now\n", err
      assert_equal stop.request[:id], Wf::Daemon::StopFlag.new(env).request&.fetch(:id)
      assert_equal 0, stop.wait(timeout: nil, out: StringIO.new)
      refute Wf::Daemon::Stopping.waiting?(env), "the stop kept its lock after its wait"
    ensure
      # A start that was not refused spawned a daemon with no child.
      request(env, { "op" => "stop", "id" => "s-0000", "why" => nil }) if env && Wf::Daemon::Client.running?(env)
      stop&.release
    end
  end

  # --- wf daemon stop ---

  def test_stop_pauses_a_script_run_and_an_owner_run_then_the_daemon_stops
    with_env do |env, dir|
      repo = project(env, dir)
      script_pid, script_run = terminal_run(env, repo, "script", "script.started")
      owner_pid, owner_run = terminal_run(env, repo, "owner", "turn.started")
      daemon, thread = start_daemon(env)

      code, out, err = daemon_wf(env, "stop", "--why", "kernel update")
      assert_equal 0, code, err
      lines = out.lines.map(&:chomp)
      assert_equal "wf: pausing 2 runs; no new steps will start", lines[0]
      s, o = "#{script_run}@acme/storefront", "#{owner_run}@acme/storefront"
      assert_includes lines[1..2], "  #{o}   owner   approve   waiting on the owner   in a terminal"
      assert(lines[1..2].any? { |l| l.start_with?("  #{s}   script   work   script (until ") })
      assert_includes lines, "  #{s}   script   paused (after work)"
      assert_includes lines, "  #{o}   owner   paused (waiting on the owner)"
      assert_equal "wf: 2 runs paused; the daemon stopped. wf daemon start, then wf daemon resume --all", lines.last

      store = store_for(env, repo)
      id = Wf::Daemon::StopFlag.new(env).request[:id]
      assert_match(/\As-\h{4}\z/, id)
      assert_equal({ "by" => "owner", "why" => "kernel update", "stop" => id, "waiting" => nil },
                   paused(store.events(script_run)))
      assert_equal({ "by" => "owner", "why" => "kernel update", "stop" => id, "waiting" => "owner" },
                   paused(store.events(owner_run)))
      assert_equal [75, 75], [exit_code(script_pid), exit_code(owner_pid)]
      assert_equal 0, thread.join(5)&.value

      refused = Process.spawn(env, RbConfig.ruby, FIXTURE, repo, "run", "owner", "go", err: File.join(dir, "refused"))
      @pids << refused
      assert_equal 1, exit_code(refused)
      assert_includes File.read(File.join(dir, "refused")), "wf is stopping (kernel update)"
    ensure
      stop_daemon(daemon, thread)
    end
  end

  def test_without_a_daemon_a_terminal_run_pauses_and_the_stop_says_so
    with_env do |env, dir|
      repo = project(env, dir)
      pid, run = terminal_run(env, repo, "owner", "turn.started")
      code, out, err = daemon_wf(env, "stop")
      assert_equal 0, code, err
      assert_includes out, "  #{run}@acme/storefront   owner   paused (waiting on the owner)\n"
      assert_equal "wf: 1 run paused; the daemon was not running. wf daemon start, then wf daemon resume --all\n",
                   out.lines.last
      assert_equal 75, exit_code(pid)
    end
  end

  def assert_cut(env, repo, pid, run, code, out)
    assert_equal 1, code
    q = "#{run}@acme/storefront"
    assert_includes out, "  #{q}   long   stopped mid-step; it is stale: wf resume --background #{q}\n"
    assert_equal "wf: 0 runs paused, 1 stopped mid-step; the daemon was not running. " \
                 "wf daemon start, then wf daemon resume --all\n", out.lines.last
    _, status = Process.wait2(pid)
    @pids.delete(pid)
    assert_equal "KILL", Signal.signame(status.termsig)
    events = store_for(env, repo).events(run)
    refute_includes types(events), "script.ended"
    refute_includes types(events), "run.paused"
    assert Wf::Signatures.project(events).running?
  end

  def test_the_timeout_kills_a_step_that_outlasts_it
    with_env do |env, dir|
      repo = project(env, dir)
      pid, run = terminal_run(env, repo, "long", "script.started")
      code, out, = daemon_wf(env, "stop", "--timeout", "1s")
      assert_cut(env, repo, pid, run, code, out)
      assert_includes out, "wf: waiting on 1 step; ctrl-c leaves the rest to finish, wf daemon stop --now stops them\n"
    end
  end

  def test_the_configured_stop_timeout_acts_as_timeout
    with_env do |env, dir|
      repo = project(env, dir, config: %([daemon]\nstop_timeout = "1s"\n))
      pid, run = terminal_run(env, repo, "long", "script.started")
      code, out, = daemon_wf(env, "stop")
      assert_cut(env, repo, pid, run, code, out)
    end
  end

  def test_now_kills_at_once
    with_env do |env, dir|
      repo = project(env, dir)
      pid, run = terminal_run(env, repo, "long", "script.started")
      code, out, = daemon_wf(env, "stop", "--now")
      assert_cut(env, repo, pid, run, code, out)
      refute_includes out, "wf: waiting on"
    end
  end

  def test_a_run_the_daemon_holds_is_said_to_be_recovered_when_cut
    with_env do |env, dir|
      repo = project(env, dir)
      _pid, run = terminal_run(env, repo, "long", "script.started")
      store = store_for(env, repo)
      request = Wf::Daemon::StopFlag.new(env).write!(why: "kernel update")
      stop = Wf::Daemon::Stopping.new(env, request: request, daemon: nil, held: [[store.root, run]], clock: fast_clock)
      out = StringIO.new
      assert_equal 1, stop.wait(timeout: 0, out: out)
      assert_match(/^  #{run}@acme\/storefront   long   stopped mid-step \(script \(sleep 60\) \d+s\); recovered at the next start$/,
                   out.string)
    end
  end

  def test_ctrl_c_leaves_the_request_and_the_runs_to_pause
    with_env do |env, dir|
      repo = project(env, dir)
      terminal_run(env, repo, "long", "script.started")
      clock = Wf::FakeClock.new.tap { |c| c.on_tick { raise Interrupt } }
      code, out, = daemon_wf(env, "stop", "--why", "kernel update", clock: clock)
      assert_equal 1, code
      assert_equal "wf: left the rest to finish; they pause as their steps end\n", out.lines.last
      assert_equal "kernel update", Wf::Daemon::StopFlag.new(env).request[:why]
    end
  end

  def test_a_bad_timeout_is_refused_before_anything_is_written
    with_env do |env|
      code, _out, err = daemon_wf(env, "stop", "--timeout", "soon")
      assert_equal 64, code
      assert_equal %(wf: --timeout must be "none" or a duration like "15m"\n), err
      assert_nil Wf::Daemon::StopFlag.new(env).request
      assert_equal 64, daemon_wf(env, "stop", "--why").first
    end
  end

  # A run that pauses and exits between the stop's read of its log and its
  # check of the run's lock: the stop still says it paused before it ends.
  def test_a_run_that_pauses_between_a_poll_and_its_live_check_is_said_to_have_paused
    with_env do |env, dir|
      repo = project(env, dir)
      store = store_for(env, repo)
      Wf::Projects.new(env).note(Wf::Project.resolve(cwd: repo, env: env))
      request = Wf::Daemon::StopFlag.new(env).write!(why: nil)
      held = Queue.new
      release = Queue.new
      runner = Thread.new do
        store.hold_run("r-0001") do
          store.append("r-0001", type: "workflow.bound", author: "runner", payload: { "workflow" => "owner" })
          store.append("r-0001", type: "run.started", author: "runner", payload: {})
          held << true
          release.pop
          store.append("r-0001", type: "run.paused", author: "runner",
                                 payload: { "by" => "owner", "why" => nil, "stop" => request[:id], "waiting" => "owner" })
        end
      end
      held.pop
      reads = 0
      machine = Wf::Stores.method(:machine)
      Wf::Stores.define_singleton_method(:machine) do |**kw|
        machine.call(**kw).tap do |stores|
          stores.define_singleton_method(:events) do |run|
            super(run).tap do
              # The second read is the poll's: the run pauses and exits right after it.
              if (reads += 1) == 2
                release << true
                runner.join
              end
            end
          end
        end
      end
      out = StringIO.new
      stop = Wf::Daemon::Stopping.new(env, request: request, daemon: nil, clock: fast_clock)
      assert_equal 0, stop.wait(timeout: nil, out: out)
      assert_includes out.string, "  r-0001@acme/storefront   owner   paused (waiting on the owner)\n"
      assert_equal "wf: 1 run paused; the daemon was not running. wf daemon start, then wf daemon resume --all\n",
                   out.string.lines.last
    ensure
      Wf::Stores.define_singleton_method(:machine, machine) if machine
      release&.push(true)
      runner&.join
    end
  end

  # The daemon still holds a run wf could not kill, so it will not exit:
  # the stop says so and ends rather than wait for it.
  def test_a_daemon_left_holding_a_run_that_was_not_stopped_is_not_waited_on
    with_env do |env, dir|
      repo = project(env, dir)
      store = store_for(env, repo)
      Wf::Projects.new(env).note(Wf::Project.resolve(cwd: repo, env: env))
      children = 1
      daemon, thread = start_daemon(env, children: -> { children })
      store.hold_run("r-0001") do
        store.append("r-0001", type: "workflow.bound", author: "runner", payload: { "workflow" => "long" })
        store.append("r-0001", type: "run.started", author: "runner", payload: {})
        request = Wf::Daemon::StopFlag.new(env).write!(why: nil)
        answer = request(env, { "op" => "stop", "id" => request[:id], "why" => nil })
        stop = Wf::Daemon::Stopping.new(env, request: request, daemon: answer, held: [[store.root, "r-0001"]],
                                             clock: fast_clock, kill: ->(*) {})
        out = StringIO.new
        waiter = Thread.new { stop.wait(timeout: 0, out: out) }
        assert waiter.join(10), "the stop waited on a daemon that cannot exit"
        assert_equal 1, waiter.value
        assert_includes out.string, "  r-0001@acme/storefront   long   not stopped: its lock names no runner wf can signal\n"
        assert_equal "wf: 0 runs paused, 1 not stopped; the daemon is still up, holding r-0001@acme/storefront: " \
                     "once its runner has exited, the daemon stops\n", out.string.lines.last
      ensure
        waiter&.kill
      end
      children = 0
      child_exited
      assert_equal 0, thread.join(5)&.value
    ensure
      stop_daemon(daemon, thread)
    end
  end

  def test_a_run_that_cannot_be_killed_is_named_and_not_waited_on
    with_env do |env, dir|
      repo = project(env, dir)
      store = store_for(env, repo)
      Wf::Projects.new(env).note(Wf::Project.resolve(cwd: repo, env: env))
      store.hold_run("r-0001") do
        store.append("r-0001", type: "workflow.bound", author: "runner", payload: { "workflow" => "long" })
        store.append("r-0001", type: "run.started", author: "runner", payload: {})
        request = Wf::Daemon::StopFlag.new(env).write!(why: nil)
        stop = Wf::Daemon::Stopping.new(env, request: request, daemon: nil, clock: fast_clock, kill: ->(*) {})
        out = StringIO.new
        assert_equal 1, stop.wait(timeout: 0, out: out)
        assert_includes out.string, "  r-0001@acme/storefront   long   not stopped: its lock names no runner wf can signal\n"
      end
    end
  end
  # A run that pauses on its own just before --now gets to it: the kill
  # finds no runner to signal, and the stop says it paused rather than that
  # it could not be stopped.
  def test_a_run_that_pauses_just_before_its_kill_is_said_to_have_paused
    with_env do |env, dir|
      repo = project(env, dir)
      store = store_for(env, repo)
      Wf::Projects.new(env).note(Wf::Project.resolve(cwd: repo, env: env))
      request = Wf::Daemon::StopFlag.new(env).write!(why: nil)
      held = Queue.new
      release = Queue.new
      runner = Thread.new do
        store.hold_run("r-0001") do
          store.append("r-0001", type: "workflow.bound", author: "runner", payload: { "workflow" => "owner" })
          store.append("r-0001", type: "run.started", author: "runner", payload: {})
          held << true
          release.pop
          store.append("r-0001", type: "run.paused", author: "runner",
                                 payload: { "by" => "owner", "why" => nil, "stop" => request[:id], "waiting" => "owner" })
        end
      end
      held.pop
      pauses = lambda do |*|
        release << true
        runner.join
        nil
      end
      out = StringIO.new
      stop = Wf::Daemon::Stopping.new(env, request: request, daemon: nil, clock: fast_clock, kill: pauses)
      assert_equal 0, stop.wait(timeout: 0, out: out)
      assert_includes out.string, "  r-0001@acme/storefront   owner   paused (waiting on the owner)\n"
      refute_includes out.string, "not stopped"
      assert_equal "wf: 1 run paused; the daemon was not running. wf daemon start, then wf daemon resume --all\n",
                   out.string.lines.last
    ensure
      release&.push(true)
      runner&.join
    end
  end

  # Something besides the killed runner still holds the run's lock (a child
  # that inherited its fd): the stop names the run and ends rather than wait
  # for the lock forever.
  def test_a_run_whose_lock_outlives_its_killed_runner_is_named_and_not_waited_on
    with_env do |env, dir|
      repo = project(env, dir)
      store = store_for(env, repo)
      Wf::Projects.new(env).note(Wf::Project.resolve(cwd: repo, env: env))
      store.hold_run("r-0001") do
        store.append("r-0001", type: "workflow.bound", author: "runner", payload: { "workflow" => "long" })
        store.append("r-0001", type: "run.started", author: "runner", payload: {})
        request = Wf::Daemon::StopFlag.new(env).write!(why: nil)
        # Nothing frees the lock, so the stop's clock need not give it time.
        stop = Wf::Daemon::Stopping.new(env, request: request, daemon: nil, clock: Wf::FakeClock.new, kill: ->(*) { 4242 })
        out = StringIO.new
        waiter = Thread.new { stop.wait(timeout: 0, out: out) }
        assert waiter.join(10), "the stop waited forever on a lock its killed runner no longer holds"
        assert_equal 1, waiter.value
        assert_includes out.string, "  r-0001@acme/storefront   long   not stopped: its runner was killed, " \
                                    "but something still holds its lock\n"
        assert_match(/\Awf: 0 runs paused, 1 not stopped; /, out.string.lines.last)
      ensure
        waiter&.kill
      end
    end
  end
end
