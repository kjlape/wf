# frozen_string_literal: true

require "test_helper"
require "open3"
require "rbconfig"

# Cycle daemon 05 with 09: `wf daemon stop` and the runs the daemon's own
# children hold (`wf run --background`; the child is the fixture, wf with the
# fake adapter). The daemon waits for its children to pause before it exits;
# `--now` kills them and their registry entries stay for recovery (08); and
# slice 10's start and `resume --all` carry a paused run on to done.
class DaemonStopHeldRunsTest < Minitest::Test
  include WfTestHelpers

  CHILD = File.expand_path("fixtures/wf-daemon-child", __dir__)
  GIT_ENV = { "GIT_AUTHOR_NAME" => "t", "GIT_AUTHOR_EMAIL" => "t@example.invalid",
              "GIT_COMMITTER_NAME" => "t", "GIT_COMMITTER_EMAIL" => "t@example.invalid" }.freeze
  Status = Struct.new(:success?)

  # :gated's first step waits until the test creates <tmp>/gate, so a stop
  # is under way while the daemon's child still holds its run.
  WORKFLOW = <<~RUBY
    script :gate, run: "until [ -e ../gate ]; do sleep 0.01; done"
    script :finish, run: "true"
    script :slow, run: "echo $$ > pid && mv pid slow.pid; exec sleep 30"
    script :once, run: "test -f once && exit 0; touch once; echo $$ > pid && mv pid slow.pid; exec sleep 30"

    workflow :gated do
      step :gate, by: :gate
      step :finish, by: :finish
    end

    workflow :slow do
      step :slow, by: :slow
    end

    workflow :once do
      step :once, by: :once
    end
  RUBY

  def setup
    # A short prefix: a unix socket path is limited to 107 bytes.
    @tmp = File.realpath(Dir.mktmpdir("wfd"))
    @env = { "XDG_STATE_HOME" => File.join(@tmp, "s"), "XDG_CONFIG_HOME" => File.join(@tmp, "c"),
             "HOME" => @tmp, "PATH" => ENV.fetch("PATH"), **GIT_ENV }
    Wf::OwnerKey.init!(Wf::OwnerKey.dir(@env))
    @notes = repo("notes")
    @pids = []
    @threads = []
    @daemons = []
  end

  def teardown
    FileUtils.touch(File.join(@tmp, "gate")) # frees any gated script
    @daemons.each { |daemon, _| daemon.stop }
    @daemons.each { |_, thread| thread.join(5) }
    @threads.each { |t| t.join(10) }
    pids = @pids + registry.all.filter_map { |e| e["pid"] }
    Dir.glob(File.join(@tmp, "*", "slow.pid")).each { |f| pids << File.read(f).to_i }
    pids.compact.uniq.each do |pid|
      Process.kill("KILL", -pid)
    rescue Errno::ESRCH, Errno::EPERM
      begin
        Process.kill("KILL", pid)
      rescue Errno::ESRCH, Errno::EPERM
        nil
      end
    end
    pids.compact.each do |pid|
      Process.wait(pid, Process::WNOHANG)
    rescue Errno::ECHILD
      nil
    end
    FileUtils.rm_rf(@tmp)
  end

  def repo(name)
    dir = File.join(@tmp, name)
    FileUtils.mkdir_p(dir)
    git(dir, "init", "--quiet", "--initial-branch=main")
    File.write(File.join(dir, "workflow.rb"), WORKFLOW)
    git(dir, "add", "-A")
    git(dir, "commit", "--quiet", "-m", "init")
    Wf::Trust.from_env(@env).trust!(Wf::Loader.digest(WORKFLOW))
    dir
  end

  def git(dir, *args)
    out, err, st = Open3.capture3(GIT_ENV, "git", "-C", dir, *args)
    raise err unless st.success?

    out
  end

  # A daemon in a thread of this process; returns its thread. herdr is a
  # stub that is up (recovery, 08).
  def start_daemon
    @out = StringIO.new
    daemon = Wf::Daemon.new(env: @env, out: @out, signals: [], wf_argv: [RbConfig.ruby, CHILD],
                            herdr_up: ->(_env) { true }, mux_poll: 0.01)
    thread = Thread.new { daemon.run }
    @daemons << [daemon, thread]
    wait_for { Wf::Daemon::Client.running?(@env) }
    thread
  end

  # A clock whose polls last a moment, so the stop watches quickly.
  def fast_clock = Wf::FakeClock.new.tap { |c| c.on_tick { sleep 0.02 } }

  def wf(*args, cwd: @tmp, clock: fast_clock)
    out = StringIO.new
    err = StringIO.new
    code = Wf::CLI.start(args, env: @env, cwd: cwd, out: out, err: err, clock: clock)
    [code, out.string, err.string]
  end

  # `wf daemon stop <args>` in a thread, whose value is [code, out, err].
  def stop_in_thread(*args)
    thread = Thread.new { wf("daemon", "stop", *args) }
    @threads << thread
    thread
  end

  def wait_for(seconds = 15)
    deadline = Time.now + seconds
    until (got = yield)
      raise "timed out" if Time.now > deadline

      sleep 0.02
    end
    got
  end

  def request(req) = Wf::Daemon::Client.request(@env, req, timeout: 5)
  def flag = Wf::Daemon::StopFlag.new(@env)
  def registry = Wf::Daemon::Registry.new(Wf::Daemon::Paths.new(@env).held_dir)
  def store = Wf::Store.new(Wf::Project.resolve(cwd: @notes, env: @env).state_root, clock: Wf::Clock.new)
  def state(run) = Wf::Signatures.project(store.events(run))
  def types(run) = store.events(run).map { |e| e["type"] }

  # A run in the daemon; its child's pid is kept for teardown.
  def background(workflow)
    code, out, err = wf("run", workflow, "--background", "x", cwd: @notes, clock: Wf::FakeClock.new)
    assert_equal 0, code, err
    run = out[/\Awf: (r-\h+) started in the daemon/, 1] or flunk("no run id in #{out.inspect}")
    @pids << registry.all.find { |e| e["run"] == run }&.fetch("pid")
    run
  end

  # `wf daemon start` through the user unit, whose systemctl starts a
  # daemon in this process; [code, out, err].
  def daemon_start
    unit = File.join(@env["HOME"], ".config", "systemd", "user", "wf-daemon.service")
    FileUtils.mkdir_p(File.dirname(unit))
    File.write(unit, "[Service]\n")
    systemctl = lambda do |*argv|
      next ["", "", Status.new(true)] if argv.last == "show-environment"
      start_daemon
      ["", "", Status.new(true)]
    end
    out = StringIO.new
    err = StringIO.new
    code = Wf::Daemon::Command.new(env: @env, cwd: @tmp, out: out, err: err, clock: Wf::Clock.new,
                                   bin_dir: Wf::CLI::BIN_DIR, run: systemctl).call(["start"])
    [code, out.string, err.string]
  end

  # Waits for the stop to reach the daemon (status says stopping).
  def await_stopping = wait_for { request({ "op" => "status" })["stopping"] }

  def test_stop_pauses_a_run_the_daemons_child_holds_and_the_daemon_exits_once_it_has_no_child
    daemon = start_daemon
    run = background("gated")
    pid = registry.all.first["pid"]
    wait_for { types(run).include?("script.started") }

    stop = stop_in_thread("--why", "kernel update")
    await_stopping
    # Each answer is a pass of the loop, which ends once drained: the second
    # comes after a pass that saw the stop and the child, so kept serving.
    2.times { assert request({ "op" => "status" })["stopping"] }
    assert daemon.alive?, "the daemon exited while its child still held #{run}"
    assert_equal [run], registry.all.map { |e| e["run"] }

    FileUtils.touch(File.join(@tmp, "gate"))
    code, out, err = stop.value
    assert_equal 0, code, err
    q = "#{run}@notes"
    assert_includes out, "  #{q}   gated   paused (after gate)\n"
    assert_equal "wf: 1 run paused; the daemon stopped. wf daemon start, then wf daemon resume --all\n", out.lines.last
    assert_equal 0, daemon.join(5)&.value
    assert_equal :paused, state(run).state
    assert_equal flag.request[:id], state(run).paused[:stop]
    assert_empty registry.all
    assert_raises(Errno::ECHILD) { Process.wait(pid, Process::WNOHANG) } # the daemon reaped it
  end

  def test_now_kills_a_run_the_daemons_child_holds_and_keeps_its_registry_entry_for_recovery
    daemon = start_daemon
    run = background("slow")
    wait_for { File.exist?(File.join(@notes, "slow.pid")) }

    code, out, = wf("daemon", "stop", "--now")
    assert_equal 1, code
    q = "#{run}@notes"
    assert_match(/^  #{q}   slow   stopped mid-step \(.*\); recovered at the next start$/, out)
    assert_equal "wf: 0 runs paused, 1 stopped mid-step; the daemon stopped. " \
                 "wf daemon start, then wf daemon resume --all\n", out.lines.last
    assert_equal 0, daemon.join(5)&.value
    assert_equal [run], registry.all.map { |e| e["run"] }
    assert_equal :running, state(run).state
    refute store.live?(run)
  end

  def test_start_and_resume_are_refused_while_the_daemon_waits_for_its_child
    start_daemon
    run = background("gated")
    wait_for { types(run).include?("script.started") }
    stop = stop_in_thread("--why", "kernel update")
    await_stopping

    start = request({ "op" => "start", "root" => store.root, "dir" => @notes, "workflow" => "gated",
                      "request" => "x", "env" => @env.slice(*Wf::Daemon::ENV_KEYS) })
    assert_equal({ "ok" => false, "error" => "the daemon is stopping (kernel update)" }, start)
    resume = request({ "op" => "resume", "root" => store.root, "dir" => @notes, "run" => run, "env" => {} })
    assert_equal({ "ok" => false, "error" => "the daemon is stopping (kernel update)" }, resume)
    assert_equal [run], registry.all.map { |e| e["run"] }
    assert_equal [run], store.runs

    FileUtils.touch(File.join(@tmp, "gate"))
    assert_equal 0, stop.value.first
  end

  def test_a_run_paused_by_stop_reaches_done_after_start_and_resume_all
    first = start_daemon
    run = background("gated")
    wait_for { types(run).include?("script.started") }
    stop = stop_in_thread
    await_stopping
    FileUtils.touch(File.join(@tmp, "gate"))
    assert_equal 0, stop.value.first
    assert_equal 0, first.join(5)&.value
    assert_equal :paused, state(run).state

    code, out, err = daemon_start
    assert_equal 0, code, err
    assert_equal "wf: the daemon is running (wf #{Wf::VERSION}, pid #{Process.pid}); " \
                 "1 run is paused (wf daemon resume --all, or wf tui)\n", out
    refute flag.request

    code, out, err = wf("daemon", "resume", "--all")
    assert_equal [0, "wf: resumed 1 run (#{run}@notes)\n"], [code, out], err
    @pids << registry.all.first&.fetch("pid")
    wait_for { state(run).state == :done }
    assert_includes types(run), "run.resumed"
    wait_for { registry.all.empty? }
  end

  # Slices 08 and 09 together: after a graceful stop the next start has
  # nothing to recover; the paused run's entry went when its child was
  # reaped, and the run waits for the owner (pitch section 5).
  def test_a_start_after_a_graceful_stop_recovers_nothing_and_the_run_stays_paused
    first = start_daemon
    run = background("gated")
    wait_for { types(run).include?("script.started") }
    stop = stop_in_thread
    await_stopping
    FileUtils.touch(File.join(@tmp, "gate"))
    assert_equal 0, stop.value.first
    assert_equal 0, first.join(5)&.value
    assert_empty registry.all
    events = store.events(run).size

    code, _, err = daemon_start
    assert_equal 0, code, err
    wait_for { @daemons.last.first.recovery&.done? }
    assert_equal :paused, state(run).state
    assert_equal events, store.events(run).size
    assert_equal "unknown", @daemons.last.first.recovery.herdr, "no candidate: herdr is not waited for"
    refute_includes @out.string, "recovering"
    assert_empty registry.all
  end

  # Done check 4 (D6): a daemon child killed by --now keeps its entry, and
  # the next start recovers it, rerunning the script step it was cut in.
  def test_a_run_killed_by_now_is_recovered_by_the_next_start
    first = start_daemon
    run = background("once")
    wait_for { File.exist?(File.join(@notes, "slow.pid")) }
    code, = wf("daemon", "stop", "--now")
    assert_equal 1, code
    assert_equal 0, first.join(5)&.value
    assert_equal [run], registry.all.map { |e| e["run"] }

    code, _, err = daemon_start
    assert_equal 0, code, err
    wait_for { state(run).state == :done && registry.all.empty? && @daemons.last.first.recovery&.done? }
    rec = store.events(run).find { |e| e["type"] == "run.recovered" } or flunk("no run.recovered")
    assert_equal ["once", "script", true], rec["payload"].values_at("step", "kind", "rerun")
    assert_equal 2, types(run).count("script.started")
    assert_equal "unknown", @daemons.last.first.recovery.herdr, "a workflow without agents does not wait for herdr"
    assert_includes @out.string, "recovered #{run}@notes (script once)"
  end
end
