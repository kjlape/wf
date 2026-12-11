# frozen_string_literal: true

require "test_helper"
require "socket"
require "rbconfig"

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
    f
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

  # A crashed daemon leaves its entries behind; a terminal that resumed the
  # run since holds it now.
  def test_an_entry_a_crashed_daemon_left_does_not_put_a_terminals_run_in_the_daemon
    a_run("r-1")
    hold("r-1", advertises: true)
    registry = Wf::Daemon::Registry.new(Wf::Daemon::Paths.new(@env).held_dir)
    [999_999, nil].each do |pid|
      registry.put("run" => "r-1", "root" => @store.root, "dir" => @tmp, "pid" => pid)
      assert_refused "wf: the daemon is not running; wf daemon start (or wf daemon install), then wf detach r-1", "r-1"
    end
  end

  # A launch writes its entry before it knows its child's pid.
  def test_a_run_the_daemon_is_launching_is_already_in_the_daemon
    a_run("r-1")
    hold("r-1")
    Wf::Daemon::Registry.new(Wf::Daemon::Paths.new(@env).held_dir)
                        .put("run" => "r-1", "root" => @store.root, "dir" => @tmp, "pid" => nil)
    assert_refused "wf: r-1 is already in the daemon", "r-1"
  end

  # The log names the daemon's child though the registry has lost its entry.
  def test_a_run_whose_runner_said_it_is_the_daemons_is_already_in_the_daemon
    a_run("r-1")
    hold("r-1")
    @store.append("r-1", type: "run.started", author: "runner",
                         payload: { "cause" => "resume", "pid" => Process.pid, "holder" => "daemon", "host" => Socket.gethostname })
    assert_refused "wf: r-1 is already in the daemon", "r-1"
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

  # Slice 02: Detach.move, past check!, with the signal caught here. A
  # runner that never hands over is waited for, then reported.
  def test_move_signals_the_lock_file_pid_and_says_when_nothing_comes
    a_run("r-1")
    hold("r-1", pid: 4242, advertises: true)
    sent = []
    err = assert_raises(Wf::Detach::Refused) do
      Wf::Detach.move(store: @store, run: "r-1", shown: "r-1", env: @env, pid: 4242, wait: 0.3,
                      kill: ->(sig, pid) { sent << [sig, pid] })
    end
    assert_equal [["USR1", 4242]], sent
    assert_equal "wf: r-1's runner did not hand it to the daemon within 0.3 s; it moves at its next safe point",
                 err.message
  end

  # Only a pid check! passed is signalled: when the run changed hands since,
  # it is checked again (here another wf detach has moved it to the daemon).
  def test_move_does_not_signal_a_runner_that_took_the_run_after_the_check
    a_run("r-1")
    hold("r-1", pid: 4343)
    Wf::Daemon::Registry.new(Wf::Daemon::Paths.new(@env).held_dir)
                        .put("run" => "r-1", "root" => @store.root, "dir" => @tmp, "pid" => 4343)
    sent = []
    err = assert_raises(Wf::Detach::Refused) do
      Wf::Detach.move(store: @store, run: "r-1", shown: "r-1", env: @env, pid: 4242, wait: 0.3,
                      kill: ->(sig, pid) { sent << [sig, pid] })
    end
    assert_equal [[], "wf: r-1 is already in the daemon"], [sent, err.message]
  end

  # A second wf detach while the first hands the run over: the runner has
  # let go (its process, this one, still waits on the daemon) and the
  # daemon's child has not started.
  def test_a_run_between_its_terminal_and_the_daemon_is_not_called_stale
    a_run("r-1")
    hold("r-1", advertises: true).close
    @store.append("r-1", type: "run.detached", author: "runner", payload: { "step" => "build" })
    @store.append("r-1", type: "step.reported", author: "agent:r-1/dev", payload: { "step" => "build", "exit" => "done" })
    assert_refused "wf: r-1 left its terminal, but the daemon has not started it yet; check wf show r-1", "r-1"
  end

  # The runner that let go of it has died since, and the daemon has no
  # launch of it under way.
  def test_a_run_whose_runner_died_handing_it_over_is_stale
    a_run("r-1")
    hold("r-1", pid: 999_999_999, advertises: true).close
    @store.append("r-1", type: "run.detached", author: "runner", payload: { "step" => "build" })
    assert_refused "wf: r-1 is stale (no runner holds it); wf resume r-1 --background", "r-1"
  end

  def refusal(pid: 4242, wait: 0.2, kill: ->(*) {})
    assert_raises(Wf::Detach::Refused) do
      Wf::Detach.move(store: @store, run: "r-1", shown: "r-1", env: @env, pid: pid, wait: wait, kill: kill)
    end.message
  end

  # `wf detach <run>` in its own process, interrupted (Ctrl-C) once the block
  # returns; returns [exit code, stdout, stderr].
  def interrupted(run)
    out, err = %w[out err].map { |n| File.join(@tmp, n) }
    pid = Process.spawn(@env, RbConfig.ruby, File.expand_path("../exe/wf", __dir__), "detach", run, chdir: @tmp,
                        pgroup: true, unsetenv_others: true, in: File::NULL, out: out, err: err)
    yield
    Process.kill("INT", pid)
    [Process.wait2(pid)[1].exitstatus, File.read(out), File.read(err)].tap { pid = nil }
  ensure
    if pid
      Process.kill("KILL", pid)
      Process.wait(pid)
    end
  end

  # Ctrl-C while wf detach waits: the runner has been asked, and will move
  # the run at its next safe point all the same.
  def test_ctrl_c_once_the_runner_is_asked_says_the_run_still_moves
    asked = File.join(@tmp, "asked")
    runner = Process.spawn(RbConfig.ruby, "-e", <<~RUBY, pgroup: true, out: File.join(@tmp, "ready"))
      trap("USR1") { File.write(#{asked.dump}, "") }
      puts "ready"; $stdout.flush
      sleep
    RUBY
    until_true { File.size?(File.join(@tmp, "ready")) }
    other = Wf::Store.new(File.join(@tmp, "other", ".wf"), clock: Wf::FakeClock.new)
    Wf::Projects.new(@env).note(NoRepo.new("other", other.root, @tmp))
    start_daemon
    { "r-1" => @store, "r-2@other" => other }.each do |id, store|
      run = a_run(id[/r-\d/], store: store)
      hold(run, store: store, pid: runner, advertises: true)
      FileUtils.rm_f(asked)
      assert_equal [130, "", "wf: stopped waiting; #{id} still moves to the daemon when it can\n"],
                   interrupted(id) { until_true { File.exist?(asked) } }
    end
  ensure
    stop_daemon
    if runner
      Process.kill("KILL", runner)
      Process.wait(runner)
    end
  end

  # Ctrl-C just as the signal is sent: the runner has been asked.
  def test_ctrl_c_as_the_runner_is_asked_says_the_run_still_moves
    a_run("r-1")
    hold("r-1", pid: 4242, advertises: true)
    err = assert_raises(Wf::Detach::StoppedWaiting) { move_interrupted }
    assert_equal "wf: stopped waiting; r-1 still moves to the daemon when it can", err.message
  end

  # Ctrl-C as the signal fails to reach a runner: nothing was asked of one.
  def test_ctrl_c_as_a_runner_that_is_gone_is_asked_is_just_an_interrupt
    a_run("r-1")
    hold("r-1", pid: 4242, advertises: true)
    err = assert_raises(Interrupt) { move_interrupted { raise Errno::ESRCH } }
    refute_kind_of Wf::Detach::StoppedWaiting, err
  end

  # Detach.move, the signal it sends followed by a Ctrl-C of this process.
  def move_interrupted
    kill = lambda do |*|
      Process.kill("INT", Process.pid)
      yield if block_given?
    end
    Wf::Detach.move(store: @store, run: "r-1", shown: "r-1", env: @env, pid: 4242, wait: 5, kill: kill)
  end

  # Before that nothing is claimed: here the daemon has yet to answer.
  def test_ctrl_c_before_the_runner_is_asked_says_nothing
    a_run("r-1")
    hold("r-1", advertises: true)
    paths = Wf::Daemon::Paths.new(@env).prepare!
    File.open(paths.lock, File::RDWR | File::CREAT) do |lock|
      lock.flock(File::LOCK_EX)
      UNIXServer.open(paths.socket) do |server|
        client = nil
        assert_equal [130, "", ""], interrupted("r-1") { client = server.accept }
        client.close
      end
    end
  end

  def until_true(seconds = 10)
    deadline = Time.now + seconds
    sleep 0.02 until (got = yield) || Time.now > deadline
    got or flunk "timed out"
  end

  # The runner let go of the run; the daemon's child has not started it.
  def test_move_that_times_out_after_the_runner_let_go_says_so
    a_run("r-1")
    lock = hold("r-1", pid: Process.pid, advertises: true)
    kill = lambda do |*|
      @store.append("r-1", type: "run.detached", author: "runner", payload: { "step" => "build" })
      lock.close
    end
    assert_equal "wf: r-1 left its terminal, but the daemon has not started it yet; check wf show r-1",
                 refusal(pid: Process.pid, kill: kill)
  end

  def test_move_whose_signal_is_not_permitted_is_another_users_runner
    a_run("r-1")
    hold("r-1", pid: 4242, advertises: true)
    assert_equal "wf: r-1 is held by another user's runner", refusal(kill: ->(*) { raise Errno::EPERM })
  end

  def test_move_whose_runner_is_gone_though_its_lock_is_held
    a_run("r-1")
    hold("r-1", pid: 999_999_999, advertises: true)
    start_daemon
    assert_equal "wf: r-1's runner could not hand it to the daemon; wf resume r-1 --background",
                 refusal(pid: 999_999_999, kill: ->(*) { raise Errno::ESRCH })
  ensure
    stop_daemon
  end

  def test_a_lock_file_gone_since_the_check_is_a_refusal
    a_run("r-1")
    hold("r-1", pid: 4242, advertises: true)
    FileUtils.rm_f(@store.run_lock_path("r-1"))
    assert_equal "wf: r-1 is stale (no runner holds it); wf resume r-1 --background", refusal
  end

  def test_a_lock_file_this_user_cannot_read_is_another_users_runner
    skip "root reads any file" if Process.uid.zero?

    a_run("r-1")
    hold("r-1", pid: 4242, advertises: true)
    File.chmod(0, @store.run_lock_path("r-1"))
    assert_equal "wf: r-1 is held by another user's runner", refusal
    assert_refused "wf: r-1 is held by another user's runner", "r-1"
  end

  # A request during the last step lets the run end done (enter(DONE) is no
  # safe point); a stop wins over a detach.
  def test_move_says_when_the_run_ended_or_paused_instead
    { "run.ended" => "wf: r-1 has ended", "run.paused" => "wf: r-1 is paused; wf resume r-1 --background" }
      .each do |type, line|
        @store = Wf::Store.new(File.join(@tmp, type), clock: Wf::FakeClock.new)
        a_run("r-1")
        hold("r-1", pid: 4242, advertises: true)
        kill = ->(*) { @store.append("r-1", type: type, author: "runner", payload: { "cause" => "done", "rc" => 0 }) }
        err = assert_raises(Wf::Detach::Refused) do
          Wf::Detach.move(store: @store, run: "r-1", shown: "r-1", env: @env, pid: 4242, wait: 5, kill: kill)
        end
        assert_equal line, err.message
      end
  end

  # Ctrl-C during a handover the daemon refused: the runner takes the run
  # back and ends it.
  def test_a_run_its_runner_kept_and_then_ended_has_ended
    a_run("r-1")
    hold("r-1", pid: 4242, advertises: true)
    kill = lambda do |*|
      @store.append("r-1", type: "run.detached", author: "runner", payload: { "step" => "build" })
      @store.append("r-1", type: "run.started", author: "runner",
                           payload: { "cause" => "resume", "pid" => 4242, "daemon_refused" => "no" })
      @store.append("r-1", type: "run.ended", author: "runner", payload: { "cause" => "error", "reason" => "interrupted", "rc" => 130 })
    end
    assert_equal "wf: r-1 has ended", refusal(kill: kill)
  end

  # The log says who took a run after its run.detached (run.started's
  # holder): another terminal's runner is never the daemon's, even one that
  # took the run and finished it between two polls.
  def taken_by(holder, *then_types)
    a_run("r-1")
    f = hold("r-1", pid: 4242, advertises: true)
    kill = lambda do |*|
      @store.append("r-1", type: "run.detached", author: "runner", payload: { "step" => "build" })
      f.close
      @store.append("r-1", type: "run.started", author: "runner",
                           payload: { "cause" => "resume", "pid" => 4343, "holder" => holder })
      then_types.each { |t| @store.append("r-1", type: t, author: "runner", payload: { "cause" => "done", "rc" => 0 }) }
      hold("r-1", pid: 4343, advertises: holder == "terminal") if then_types.empty?
    end
    Wf::Detach.move(store: @store, run: "r-1", shown: "r-1", env: @env, pid: 4242, wait: 2, kill: kill)
  end

  def test_a_run_another_terminal_took_is_held_by_another_runner
    assert_equal ["wf: r-1 is now held by another runner"], taken_by("terminal")
  end

  def test_a_run_another_terminal_took_and_finished_has_ended
    err = assert_raises(Wf::Detach::Refused) { taken_by("terminal", "run.ended") }
    assert_equal "wf: r-1 has ended", err.message
  end

  def test_a_run_the_daemons_child_took_is_in_the_daemon_even_once_it_ended
    assert_match(/\Awf: r-1 is now in the daemon/, taken_by("daemon", "run.ended").first)
  end

  # Slice 04: a run in a script step moves when the script ends (Q6). wf
  # detach signals its runner (a process this test spawned, which traps the
  # signal and counts it), says so, and exits 0 at once; asking again says
  # the same and changes nothing.
  def test_a_run_in_a_script_step_is_asked_and_wf_detach_returns_at_once
    a_run("r-20d4")
    @store.append("r-20d4", type: "step.entered", author: "runner", payload: { "to" => "verify_3", "trigger" => "done" })
    @store.append("r-20d4", type: "script.started", author: "runner",
                            payload: { "step" => "verify_3", "command" => "bin/test", "cwd" => @tmp })
    got = File.join(@tmp, "got")
    runner = Process.spawn(RbConfig.ruby, "-e",
                           "trap('USR1') { File.write(ARGV[0], 'x', mode: 'a') }; File.write(ARGV[1], ''); sleep",
                           got, "#{got}.ready", pgroup: true)
    deadline = Time.now + 10
    sleep 0.01 until File.exist?("#{got}.ready") || Time.now > deadline
    hold("r-20d4", pid: runner, advertises: true)
    start_daemon
    before = File.binread(@store.events_path("r-20d4"))
    line = "wf: r-20d4 is running a script (verify_3: bin/test); it moves to the daemon when the script ends\n"

    2.times do
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      assert_equal [0, line, ""], detach("r-20d4")
      assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 2, "it does not wait for the move"
    end
    sleep 0.01 until File.size?(got).to_i >= 2 || Time.now > deadline
    assert_equal "xx", File.read(got), "each wf detach signals the runner once"
    assert_equal before, File.binread(@store.events_path("r-20d4"))
  ensure
    stop_daemon
    if runner
      Process.kill("KILL", runner)
      Process.wait(runner)
    end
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
