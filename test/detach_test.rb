# frozen_string_literal: true

require "test_helper"
require "socket"

# Cycle detach 01: `wf detach <run>` refuses a run it cannot move, says why
# and how to go on, and leaves the run as it was (overview Q6, Q7). Every
# test keeps its state under a temp XDG_STATE_HOME; the only daemon is one a
# test runs in a thread, and no process is signalled.
class DetachTest < Minitest::Test
  NoRepo = Struct.new(:name, :state_root, :checkout)

  # A short prefix: a unix socket path is limited to 107 bytes.
  def setup
    @tmp = File.realpath(Dir.mktmpdir("wfd"))
    @env = { "WF_STATE_DIR" => File.join(@tmp, ".wf"), "XDG_STATE_HOME" => File.join(@tmp, "s"),
             "XDG_CONFIG_HOME" => File.join(@tmp, "c"), "HOME" => @tmp, "PATH" => ENV.fetch("PATH"),
             "HERDR_BIN_PATH" => NO_HERDR }
    @store = Wf::Store.new(@env["WF_STATE_DIR"], clock: Wf::FakeClock.new)
    @locks = []
  end

  def teardown
    @locks.each(&:close)
    FileUtils.rm_rf(@tmp)
  end

  def detach(*args)
    out = StringIO.new
    err = StringIO.new
    code = Wf::CLI.start(["detach", *args], env: @env, cwd: @tmp, out: out, err: err, clock: Wf::FakeClock.new)
    [code, out.string, err.string]
  end

  # A run in its build step, started on this host by wf 0.9.0.
  def a_run(run, store: @store, host: Socket.gethostname, version: "0.9.0")
    store.append(run, type: "workflow.bound", author: "runner", payload: { "workflow" => "fix", "digest" => "d" })
    store.append(run, type: "run.started", author: "runner",
                      payload: { "cause" => "start", "host" => host, "runner_version" => version, "dir" => @tmp }.compact)
    store.append(run, type: "step.entered", author: "runner", payload: { "to" => "build", "trigger" => "start" })
    run
  end

  # Holds the run's lock as its runner would, the lock file saying
  # `<pid> <run>` and, when it advertises detach, ` detach`.
  def hold(run, store: @store, pid: Process.pid, advertises: false)
    f = File.open(store.run_lock_path(run), File::RDWR | File::CREAT)
    f.flock(File::LOCK_EX)
    f.write("#{pid} #{run}#{" detach" if advertises}\n")
    f.flush
    @locks << f
  end

  # Asserts the refusal line and exit 1, and that the log is byte-identical.
  def assert_refused(line, run, *args, store: @store)
    before = File.binread(store.events_path(run))
    code, out, err = detach(*args.empty? ? [run] : args)
    assert_equal [1, "", "#{line}\n"], [code, out, err]
    assert_equal before, File.binread(store.events_path(run))
  end

  def start_daemon(children: nil)
    daemon = Wf::Daemon.new(env: @env, out: StringIO.new, signals: [])
    daemon.children.define_singleton_method(:count) { children.call } if children
    thread = Thread.new { daemon.run }
    deadline = Time.now + 10
    sleep 0.02 until Wf::Daemon::Client.running?(@env) || Time.now > deadline
    @daemon = [daemon, thread]
    daemon
  end

  def stop_daemon
    daemon, thread = @daemon
    daemon&.stop
    thread&.join(5)
  end

  def test_with_no_run_named_it_prints_usage_and_exits_64
    code, out, err = detach
    assert_equal [64, ""], [code, out]
    assert_equal "usage: wf detach <run>\n", err
  end

  def test_an_ended_run_has_ended
    a_run("r-5be1")
    @store.append("r-5be1", type: "run.ended", author: "runner", payload: { "cause" => "done", "rc" => 0 })
    assert_refused "wf: r-5be1 has ended", "r-5be1"
  end

  def test_a_stale_run_is_stale
    a_run("r-91c0")
    assert_refused "wf: r-91c0 is stale (no runner holds it); wf resume r-91c0 --background", "r-91c0"
  end

  def test_a_paused_run_is_paused
    a_run("r-1")
    @store.append("r-1", type: "run.paused", author: "runner", payload: { "step" => "build" })
    assert_refused "wf: r-1 is paused; wf resume r-1 --background", "r-1"
  end

  def test_a_run_in_the_daemons_registry_is_already_in_the_daemon
    a_run("r-7a2e")
    hold("r-7a2e")
    Wf::Daemon::Registry.new(Wf::Daemon::Paths.new(@env).held_dir)
                        .put("run" => "r-7a2e", "root" => @store.root, "dir" => @tmp, "pid" => Process.pid)
    assert_refused "wf: r-7a2e is already in the daemon", "r-7a2e"
  end

  def test_a_run_started_on_another_host_is_detached_there
    a_run("r-1", host: "elsewhere")
    hold("r-1", advertises: true)
    assert_refused "wf: r-1 is held by a runner on elsewhere; detach it there", "r-1"
  end

  def test_a_run_held_by_another_users_runner
    skip "runs as root: pid 1 is this user's" if Process.uid.zero?
    skip "no /proc" unless File.exist?("/proc/1")

    a_run("r-1")
    hold("r-1", pid: 1, advertises: true)
    assert_refused "wf: r-1 is held by another user's runner", "r-1"
  end

  def test_a_runner_that_does_not_advertise_detach_is_from_an_older_wf
    a_run("r-1", version: "0.9.0")
    hold("r-1")
    assert_refused "wf: r-1's runner is from wf 0.9.0, before detach; it can't be detached", "r-1"
  end

  def test_a_runner_with_no_recorded_version_is_from_a_wf_before_detach
    a_run("r-1", version: nil)
    hold("r-1")
    assert_refused "wf: r-1's runner is from a wf before detach; it can't be detached", "r-1"
  end

  # Q6: the run's own state is reported before the daemon's.
  def test_the_older_wf_line_comes_before_the_daemon_not_running
    a_run("r-1")
    hold("r-1")
    refute Wf::Daemon::Client.running?(@env)
    assert_refused "wf: r-1's runner is from wf 0.9.0, before detach; it can't be detached", "r-1"
  end

  def test_with_no_daemon_running_it_says_how_to_start_one
    a_run("r-c41a")
    hold("r-c41a", advertises: true)
    assert_refused "wf: the daemon is not running; wf daemon start (or wf daemon install), then wf detach r-c41a",
                   "r-c41a"
  end

  def test_while_the_daemon_is_stopping_it_says_try_again
    a_run("r-1")
    hold("r-1", advertises: true)
    daemon = start_daemon(children: -> { 1 })
    daemon.request_stop(id: "s-0001", why: "kernel update")
    assert_refused "wf: the daemon is stopping; try again once it's running", "r-1"
  ensure
    stop_daemon
  end

  # Until slice 02 builds the handover.
  def test_a_runner_that_advertises_detach_is_not_moved_yet
    a_run("r-1")
    hold("r-1", advertises: true)
    start_daemon
    assert_refused "wf: detaching a live run is not built yet", "r-1"
  ensure
    stop_daemon
  end

  def test_a_qualified_id_resolves_through_a_noted_root_and_is_echoed_as_typed
    root = File.join(@tmp, "other", ".wf")
    other = Wf::Store.new(root, clock: Wf::FakeClock.new)
    Wf::Projects.new(@env).note(NoRepo.new("other", root, nil))
    a_run("r-91c0", store: other)
    assert_refused "wf: r-91c0@other is stale (no runner holds it); wf resume r-91c0@other --background", "r-91c0",
                   "r-91c0@other", store: other
  end

  def test_an_unknown_run_is_not_found
    code, _, err = detach("r-none")
    assert_equal 1, code
    assert_equal "wf: no run r-none in #{@store.root}\n", err
  end
end
