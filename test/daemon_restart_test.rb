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
  # restart's stop is under way while it runs.
  WORKFLOW = <<~RUBY
    script :gate, run: "until [ -e ../gate ]; do sleep 0.01; done"
    script :finish, run: "true"

    workflow :gated do
      step :gate, by: :gate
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
    FileUtils.touch(File.join(@tmp, "gate")) # frees any gated script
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

  # The installed shim: wf <version>, or this wf's own without one.
  def shim(version = nil)
    FileUtils.mkdir_p(@bin)
    path = File.join(@bin, "wf")
    set = version ? "WF_TEST_VERSION=#{version}; export WF_TEST_VERSION" : "unset WF_TEST_VERSION"
    File.write(path, "#!/bin/sh\n#{set}\nexec '#{RbConfig.ruby}' '#{CHILD}' \"$@\"\n")
    File.chmod(0o755, path)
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
  def daemon(*args)
    out = StringIO.new
    err = StringIO.new
    code = Wf::Daemon::Command.new(env: @env, cwd: @tmp, out: out, err: err, clock: fast_clock, bin_dir: @bin,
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
    code, out, err = wf("run", "--background", workflow, "x", cwd: cwd)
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
  def restart(*args)
    thread = Thread.new { daemon("restart", *args) }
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
  end

  def test_status_says_nothing_of_versions_when_they_match
    shim
    code, out, err = daemon("start")
    assert_equal 0, code, err
    _, out, = daemon("status")
    assert_match(/\Adaemon    running since .+? \(wf #{Regexp.escape(Wf::VERSION)}, pid \d+\)$/, out)
    assert_nil Wf::Daemon::Version.other(@env)
  end

  def test_version_other_is_nil_without_a_daemon
    assert_nil Wf::Daemon::Version.other(@env)
  end
end
