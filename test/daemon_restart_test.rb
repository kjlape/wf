# frozen_string_literal: true

require "test_helper"
require "open3"
require "rbconfig"

# Cycle daemon 11: `wf daemon restart` moves the daemon onto the installed wf
# and resumes only what its stop paused; `wf daemon status` says when the
# daemon runs another wf. The "install" is a temp bin dir whose `wf` shim
# runs the fixture child (wf with the fake adapter); the old shim sets
# WF_TEST_VERSION, which the fixture puts in place of Wf::VERSION, and a
# self-update is rewriting the shim, as the real one does. The daemon is a
# real detached process, started and restarted as the owner's would be.
class DaemonRestartTest < Minitest::Test
  CHILD = File.expand_path("fixtures/wf-daemon-child", __dir__)
  OLD = "0.2.0"
  GIT_ENV = { "GIT_AUTHOR_NAME" => "t", "GIT_AUTHOR_EMAIL" => "t@example.invalid",
              "GIT_COMMITTER_NAME" => "t", "GIT_COMMITTER_EMAIL" => "t@example.invalid" }.freeze
  NoRepo = Struct.new(:name, :state_root, :checkout)

  # :gated's first step waits until the test creates <tmp>/gate, so the
  # restart's stop is under way while it runs; :held's until <tmp>/release,
  # so a stop's timeout kills it.
  WORKFLOW = <<~RUBY
    script :gate, run: "until [ -e ../gate ]; do sleep 0.01; done"
    script :hold, run: "until [ -e ../release ]; do sleep 0.01; done"
    script :finish, run: "true"

    workflow :gated do
      step :gate, by: :gate
      step :finish, by: :finish
    end

    workflow :held do
      step :hold, by: :hold
      step :finish, by: :finish
    end
  RUBY

  def setup
    # A short prefix: a unix socket path is limited to 107 bytes.
    @tmp = File.realpath(Dir.mktmpdir("wfd"))
    @bin = File.join(@tmp, "bin")
    @env = { "XDG_STATE_HOME" => File.join(@tmp, "s"), "XDG_CONFIG_HOME" => File.join(@tmp, "c"),
             "HOME" => @tmp, "PATH" => ENV.fetch("PATH"), "WF_BIN_DIR" => @bin, **GIT_ENV }
    Wf::OwnerKey.init!(Wf::OwnerKey.dir(@env))
    @notes = repo("notes")
    @threads = []
    @daemons = []
    shim(OLD)
  end

  def teardown
    %w[gate release].each { |f| FileUtils.touch(File.join(@tmp, f)) } # frees any waiting script
    @threads.each { |t| t.join(20) }
    pids = @daemons + registry.all.filter_map { |e| e["pid"] }
    pids << daemon_pid
    pids.compact.uniq.each { |pid| kill(pid) }
    wait_for { !Wf::Daemon.lock_held?(paths.lock) } if File.exist?(paths.lock)
    FileUtils.rm_rf(@tmp)
  end

  def kill(pid)
    Process.kill("KILL", -pid)
  rescue Errno::ESRCH, Errno::EPERM
    begin
      Process.kill("KILL", pid)
    rescue Errno::ESRCH, Errno::EPERM
      nil
    end
  end

  # The installed shim: wf <version>, or this wf's own without one; build:
  # the label bin/install would have written, else none (a checkout).
  def shim(version = nil, build: nil)
    FileUtils.mkdir_p(@bin)
    path = File.join(@bin, "wf")
    set = version ? "WF_TEST_VERSION=#{version}; export WF_TEST_VERSION" : "unset WF_TEST_VERSION"
    set += build ? "\nWF_TEST_BUILD=#{build}; export WF_TEST_BUILD" : "\nunset WF_TEST_BUILD"
    File.write(path, "#!/bin/sh\n#{set}\nexec '#{RbConfig.ruby}' '#{CHILD}' \"$@\"\n")
    File.chmod(0o755, path)
  end

  # This wf (the test process) as an install labelled `label`.
  def as_build(label)
    original = Wf.method(:build)
    Wf.define_singleton_method(:build) { label }
    yield
  ensure
    Wf.define_singleton_method(:build, original)
  end

  def repo(name, source = WORKFLOW)
    dir = File.join(@tmp, name)
    FileUtils.mkdir_p(dir)
    git(dir, "init", "--quiet", "--initial-branch=main")
    File.write(File.join(dir, "workflow.rb"), source)
    git(dir, "add", "-A")
    git(dir, "commit", "--quiet", "-m", "init")
    Wf::Trust.from_env(@env).trust!(Wf::Loader.digest(source))
    dir
  end

  def git(dir, *args)
    out, err, st = Open3.capture3(GIT_ENV, "git", "-C", dir, *args)
    raise err unless st.success?

    out
  end

  def wait_for(seconds = 20)
    deadline = Time.now + seconds
    until (got = yield)
      raise "timed out" if Time.now > deadline

      sleep 0.02
    end
    got
  end

  def paths = Wf::Daemon::Paths.new(@env)
  def registry = Wf::Daemon::Registry.new(paths.held_dir)
  def flag = Wf::Daemon::StopFlag.new(@env)
  def store(dir = @notes) = Wf::Store.new(Wf::Project.resolve(cwd: dir, env: @env).state_root, clock: Wf::Clock.new)
  def state(run, dir = @notes) = Wf::Signatures.project(store(dir).events(run))
  def types(run, dir = @notes) = store(dir).events(run).map { |e| e["type"] }

  def daemon_pid
    JSON.parse(File.read(paths.json))["pid"] if Wf::Daemon.lock_held?(paths.lock)
  rescue Errno::ENOENT, JSON::ParserError
    nil
  end

  # A stop's polls are a second each on a clock whose sleeps are short.
  def fast_clock = Wf::FakeClock.new.tap { |c| c.on_tick { sleep 0.02 } }

  # `wf daemon <args>` as this wf (Wf::VERSION), installed at @bin.
  def daemon(*args, clock: fast_clock)
    out = StringIO.new
    err = StringIO.new
    code = Wf::Daemon::Command.new(env: @env, cwd: @tmp, out: out, err: err, clock: clock, bin_dir: @bin,
                                   run: ->(*) { raise "no systemctl in tests" }, wait: 20).call(args)
    @daemons << daemon_pid
    [code, out.string, err.string]
  end

  def wf(*args, cwd: @tmp)
    out = StringIO.new
    err = StringIO.new
    code = Wf::CLI.start(args, env: @env, cwd: cwd, out: out, err: err, clock: Wf::FakeClock.new)
    [code, out.string, err.string]
  end

  def start_old_daemon
    code, out, err = daemon("start")
    assert_equal 0, code, err
    assert_match(/\Awf: the daemon is running \(wf #{Regexp.escape(OLD)}, pid \d+\)/, out)
  end

  def background(workflow, cwd: @notes)
    code, out, err = wf("run", workflow, "--background", "x", cwd: cwd)
    assert_equal 0, code, err
    out[/\Awf: (r-\h+) started in the daemon/, 1] or flunk("no run id in #{out.inspect}")
  end

  # A run in a terminal (a thread of this process, with the fake adapter).
  def terminal(workflow, cwd:)
    clock = Wf::FakeClock.new
    adapter = Wf::Adapters::Fake.new({}, clock: clock, post: ->(*) { 0 })
    thread = Thread.new do
      Wf::CLI.start(["run", workflow, "x"], env: @env, cwd: cwd, out: StringIO.new, err: StringIO.new, clock: clock,
                                            adapter: adapter)
    end
    @threads << thread
    thread
  end

  # A run paused by an earlier stop, written by hand.
  def paused_run(name, run, stop: "s-1a2b")
    root = File.join(@tmp, name, ".wf")
    st = Wf::Store.new(root, clock: Wf::FakeClock.new(Time.utc(2026, 12, 4, 8, 58)))
    Wf::Projects.new(@env).note(NoRepo.new(name, root, nil))
    st.append(run, type: "workflow.bound", author: "runner", payload: { "workflow" => "gated" })
    st.append(run, type: "run.started", author: "runner", payload: {})
    st.append(run, type: "run.paused", author: "runner",
                   payload: { "by" => "owner", "why" => "maintenance", "stop" => stop, "waiting" => nil })
    st
  end

  # wf daemon restart in a thread; the gate opens once its stop is written.
  def restart(*args, clock: fast_clock)
    thread = Thread.new { daemon("restart", *args, clock: clock) }
    wait_for { flag.request || !thread.alive? }
    FileUtils.touch(File.join(@tmp, "gate"))
    thread.value
  end

  # --- status ---

  def test_status_names_a_daemon_on_another_wf
    start_old_daemon
    code, out, err = daemon("status")
    assert_equal 0, code, err
    assert_match(/\Adaemon    running since .+? \(wf #{Regexp.escape(OLD)}, pid \d+; this wf is #{Regexp.escape(Wf::VERSION)}: wf daemon restart\)$/, out)
    assert_equal OLD, Wf::Daemon::Version.other(@env)
    assert_includes out, "herdr     not installed\n", "the fixture's daemon never asks the machine's herdr"
  end

  def test_status_says_nothing_of_versions_when_they_match
    shim
    code, out, err = daemon("start")
    assert_equal 0, code, err
    _, out, = daemon("status")
    assert_match(/\Adaemon    running since .+? \(wf #{Regexp.escape(Wf::VERSION)}, pid \d+\)$/, out)
    assert_nil Wf::Daemon::Version.other(@env)
  end

  # --- builds of one version (bin/install labels each with its commit) ---

  def start_build(build)
    shim(Wf::VERSION, build: build)
    code, _out, err = daemon("start")
    assert_equal 0, code, err
  end

  def test_status_names_a_daemon_on_another_build_of_this_version
    start_build("aaa1111")
    as_build("bbb2222+dirty") do
      _, out, = daemon("status")
      v = Regexp.escape(Wf::VERSION)
      assert_match(/\Adaemon    running since .+? \(wf #{v} \(aaa1111\), pid \d+; this wf is #{v} \(bbb2222\+dirty\): wf daemon restart\)$/, out)
      assert_equal "#{Wf::VERSION} (aaa1111)", Wf::Daemon::Version.other(@env)
    end
  end

  def test_the_same_build_has_no_note_and_status_shows_it
    start_build("aaa1111")
    as_build("aaa1111") do
      _, out, = daemon("status")
      assert_match(/\Adaemon    running since .+? \(wf #{Regexp.escape(Wf::VERSION)} \(aaa1111\), pid \d+\)$/, out)
      assert_nil Wf::Daemon::Version.other(@env)
    end
  end

  # A release gem or a checkout has no label, and a daemon.json written
  # before version_line has none: then only the versions are compared.
  def test_builds_are_compared_only_when_both_sides_have_one
    start_build("aaa1111")
    assert_nil Wf::Daemon::Version.other(@env) # this wf: a checkout
    json = JSON.parse(File.read(paths.json))
    File.write(paths.json, JSON.generate(json.except("version_line")))
    as_build("bbb2222") do
      assert_nil Wf::Daemon::Version.other(@env)
      _, out, = daemon("status")
      assert_match(/\(wf #{Regexp.escape(Wf::VERSION)}, pid \d+\)$/, out)
    end
  end

  def test_the_build_is_read_from_the_version_line_without_its_install_time
    v = Wf::Daemon::Version
    assert_equal "1590e33+dirty", v.build_of("wf 0.3.0 (1590e33+dirty, installed 2026-12-05T08:58:00Z)")
    assert_nil v.build_of("wf 0.3.0 (checkout ~/src/wf)")
    assert_nil v.build_of(nil)
    assert_equal "wf 0.3.0 (1590e33)", "wf #{v.label("0.3.0", "1590e33")}"
  end

  def test_restart_moves_the_daemon_onto_this_build
    start_build("aaa1111")
    run = background("gated")
    wait_for { types(run).include?("script.started") }
    shim(Wf::VERSION, build: "bbb2222") # bin/install of a newer commit
    as_build("bbb2222") do
      code, out, err = restart
      assert_equal 0, code, out + err
      assert_equal "wf: the daemon is on wf #{Wf::VERSION} (bbb2222); resumed 1 run (#{run}@notes)\n", out.lines.last
      assert_nil Wf::Daemon::Version.other(@env)
    end
  end

  def test_a_daemon_that_comes_back_on_the_old_build_fails
    start_build("aaa1111")
    as_build("bbb2222") do
      code, _out, err = restart # the shim is still the old build
      assert_equal 1, code
      v = Wf::VERSION
      assert_equal "wf: the daemon came back on wf #{v} (aaa1111), not #{v} (bbb2222)\n", err.lines.last
    end
  end

  def test_version_other_is_nil_without_a_daemon
    assert_nil Wf::Daemon::Version.other(@env)
  end

  # --- restart ---

  def after_resume(run, dir = @notes)
    events = store(dir).events(run)
    i = events.index { |e| e["type"] == "run.resumed" } or flunk("no run.resumed in #{run}")
    events[i..]
  end

  def test_restart_brings_the_daemon_back_on_this_wf_and_resumes_only_what_it_paused
    game = repo("game")
    paused_run("alpha", "r-aaaa") # paused by an earlier stop
    start_old_daemon
    one = background("gated")
    two = background("gated")
    there = terminal("gated", cwd: game)
    t = wait_for { store(game).runs.first }
    wait_for { [one, two].all? { |r| types(r).include?("script.started") } && types(t, game).include?("script.started") }
    shim # wf self-update

    code, out, err = restart("--why", "upgrade")
    assert_equal 0, code, out + err
    assert_equal 75, there.value
    assert_match(/^wf: pausing 3 runs; no new steps will start$/, out)
    resumed = [one, two].map { |r| "#{r}@notes" } + ["#{t}@game"]
    line = out.lines.last
    assert_match(/\Awf: the daemon is on wf #{Regexp.escape(Wf::VERSION)}; resumed 3 runs \((.+)\)\n\z/, line)
    assert_equal resumed.sort, line[/\((.+)\)/, 1].split(", ").sort
    assert_nil Wf::Daemon::Version.other(@env)
    refute flag.request

    [[one, @notes], [two, @notes], [t, game]].each do |run, dir|
      wait_for { state(run, dir).state == :done }
      events = after_resume(run, dir)
      paused = store(dir).events(run).find { |e| e["type"] == "run.paused" }
      assert_equal "upgrade", paused["payload"]["why"]
      assert_equal ["run.started", "resume"], [events[1]["type"], events[1]["payload"]["cause"]]
    end
    alpha = Wf::Store.new(File.join(@tmp, "alpha", ".wf"), clock: Wf::Clock.new)
    assert_equal :paused, Wf::Signatures.project(alpha.events("r-aaaa")).state
  end

  def test_a_run_pinned_behind_migration_steps_stays_paused_with_the_reason
    pinned = repo("pinned", "wf_version \"#{OLD}\"\n#{WORKFLOW}")
    start_old_daemon
    run = background("gated", cwd: pinned)
    wait_for { types(run, pinned).include?("script.started") }
    shim

    code, out, err = restart
    reason = "workflow.rb is pinned to wf #{OLD}; wf migrate prints the steps to #{Wf::VERSION}"
    assert_equal 1, code, out + err
    assert_includes err, "wf: #{run}@pinned stays paused: #{reason}\n"
    assert_equal "wf: the daemon is on wf #{Wf::VERSION}; resumed 0 runs\n", out.lines.last
    s = state(run, pinned)
    assert_equal :paused, s.state
    assert_equal({ cause: "restart", reason: reason }, s.not_resumed.slice(:cause, :reason))
    last = store(pinned).events(run).last
    assert_equal ["run.not_resumed", { "by" => "daemon", "cause" => "restart", "reason" => reason }],
                 [last["type"], last["payload"]]
    _, inbox, = wf("inbox", cwd: pinned)
    assert_includes inbox, "not resumed: #{reason}"
  end

  def test_a_daemon_that_comes_back_on_the_old_wf_fails_and_resumes_nothing
    start_old_daemon
    run = background("gated")
    wait_for { types(run).include?("script.started") }

    code, _out, err = restart # no self-update: the shim is still the old wf
    assert_equal 1, code
    assert_equal "wf: the daemon came back on wf #{OLD}, not #{Wf::VERSION}\n", err.lines.last
    wait_for { state(run).state == :paused }
    refute_includes types(run), "run.resumed"
  end

  # The stop's timeout kills the run that outlasts it, which the new daemon
  # recovers ("recovered at the next start"); the run that paused is
  # resumed. Exit 1: it had to kill.
  def test_a_restart_that_had_to_kill_starts_the_daemon_and_resumes_what_it_paused
    start_old_daemon
    paused = background("gated")
    killed = background("held")
    wait_for { [paused, killed].all? { |r| types(r).include?("script.started") } }
    shim
    # Each poll waits for the gated run to pause, so the 1 s timeout kills
    # only the held one.
    clock = Wf::FakeClock.new.tap { |c| c.on_tick { wait_for { state(paused).state == :paused } } }

    code, out, err = restart("--timeout", "1s", clock: clock)
    assert_equal 1, code, out + err
    assert_match(/^  #{killed}@notes   held   stopped mid-step.*; recovered at the next start$/, out)
    assert_equal "wf: the daemon is on wf #{Wf::VERSION}; resumed 1 run (#{paused}@notes)\n", out.lines.last
    assert_nil Wf::Daemon::Version.other(@env)
    refute flag.request

    wait_for { state(paused).state == :done }
    FileUtils.touch(File.join(@tmp, "release"))
    wait_for { state(killed).state == :done }
    assert_includes types(killed), "run.recovered"
  end

  def test_a_restart_whose_stop_was_interrupted_starts_nothing
    start_old_daemon
    run = background("gated")
    wait_for { types(run).include?("script.started") }
    shim

    code, out, = daemon("restart", clock: Wf::FakeClock.new.tap { |c| c.on_tick { raise Interrupt } })
    assert_equal 1, code
    assert_match(/left the rest to finish/, out)
    FileUtils.touch(File.join(@tmp, "gate"))
    wait_for { !Wf::Daemon.lock_held?(paths.lock) }
    assert flag.request, "the stop request is left"
    assert_equal :paused, state(run).state
  end

  def test_restart_refuses_unknown_arguments
    assert_equal [64, "", "usage: wf daemon restart [--why <text>] [--timeout <dur>] [--fresh-env]\n"], daemon("restart", "--now")
    assert_equal [64, "", %(wf: --timeout must be "none" or a duration like "15m"\n)],
                 daemon("restart", "--timeout", "5x")
    refute flag.request, "nothing is stopped"
  end
end
