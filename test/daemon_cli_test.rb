# frozen_string_literal: true

require "test_helper"

# Cycle daemon 01: `wf daemon run`, `start` and `status` (D10). Every test
# points XDG_STATE_HOME and XDG_CONFIG_HOME at a temp dir, and systemd is a
# recorder.
class DaemonCliTest < Minitest::Test
  Status = Struct.new(:success?)
  NoRepo = Struct.new(:name, :state_root, :checkout)

  # A short prefix: a unix socket path is limited to 107 bytes.
  def with_env
    Dir.mktmpdir("wfd") do |dir|
      dir = File.realpath(dir)
      env = { "XDG_STATE_HOME" => File.join(dir, "s"), "XDG_CONFIG_HOME" => File.join(dir, "c"), "HOME" => dir,
              "PATH" => ENV.fetch("PATH"), "HERDR_BIN_PATH" => NO_HERDR }
      yield env, dir
    end
  end

  def wf(env, *args, cwd: Dir.tmpdir, run: nil)
    out = StringIO.new
    err = StringIO.new
    code = if run
             Wf::Daemon::Command.new(env: env, cwd: cwd, out: out, err: err, clock: Wf::Clock.new,
                                     bin_dir: Wf::CLI::BIN_DIR, run: run).call(args)
           else
             Wf::CLI.start(["daemon", *args], env: env, cwd: cwd, out: out, err: err, clock: Wf::Clock.new)
           end
    [code, out.string, err.string]
  end

  def start_daemon(env)
    daemon = Wf::Daemon.new(env: env, out: StringIO.new, signals: [], herdr_up: ->(_env) { true },
                             mux_health: { tmux: ->(_env) { "installed (3.7b)" } })
    thread = Thread.new { daemon.run }
    wait_for { Wf::Daemon::Client.running?(env) }
    [daemon, thread]
  end

  def with_daemon(env)
    daemon, thread = start_daemon(env)
    yield daemon
  ensure
    daemon&.stop
    thread&.join(5)
  end

  def wait_for(seconds = 10)
    deadline = Time.now + seconds
    until yield
      raise "timed out" if Time.now > deadline

      sleep 0.05
    end
  end

  # A project root noted on this machine, with one run in it whose open step
  # is an agent turn.
  def noted_run(env, dir, name, run)
    root = File.join(dir, name, ".wf")
    store = Wf::Store.new(root, clock: Wf::FakeClock.new)
    Wf::Projects.new(env).note(NoRepo.new(name, root, nil))
    store.append(run, type: "workflow.bound", author: "runner", payload: { "workflow" => "fix" })
    store.append(run, type: "run.started", author: "runner", payload: {})
    store.append(run, type: "step.entered", author: "runner", payload: { "to" => "build", "script" => false })
    store.append(run, type: "turn.started", author: "runner", payload: { "role" => "dev", "turn" => 1 })
    store
  end

  # Holds a run's lock as its runner would, for the block.
  def holding(store, run)
    File.open(store.run_lock_path(run), File::RDWR | File::CREAT) do |f|
      f.flock(File::LOCK_EX)
      yield
    end
  end

  def test_status_without_a_daemon_says_so_and_exits_3
    with_env do |env|
      code, out, = wf(env, "status")
      assert_equal 3, code
      assert_equal "daemon    not running (wf daemon start; wf daemon install to start it at boot)\n", out
    end
  end

  def test_status_lists_the_daemon_and_every_live_run_on_the_machine
    with_env do |env, dir|
      alpha = noted_run(env, dir, "alpha", "r-aaaa")
      noted_run(env, dir, "beta", "r-bbbb") # stale: nobody holds it
      with_daemon(env) do
        holding(alpha, "r-aaaa") do
          code, out, err = wf(env, "status", cwd: dir)
          assert_equal 0, code, err
          lines = out.lines.map(&:chomp)
          assert_match(/\Adaemon    running since \S+ \(wf #{Regexp.escape(Wf::VERSION)}, pid #{Process.pid}\)\z/,
                       lines[0])
          assert_equal "herdr     up", lines[1]
          assert_equal "tmux      installed (3.7b)", lines[2]
          assert_equal "hooks     none", lines[3]
          assert_equal "agents    CLAUDE_CONFIG_DIR unset", lines[4]
          assert_equal "runs      1 live, 0 paused", lines[5]
          assert_equal "  r-aaaa@alpha   fix   build   agent turn (dev)   in a terminal", lines[6]
          assert_equal 7, lines.size
        end
      end
    end
  end

  # D19: every registered multiplexer has its line, tmux's saying so when
  # it is absent.
  def test_status_says_a_mux_is_not_installed
    with_env do |env, dir|
      daemon = Wf::Daemon.new(env: env, out: StringIO.new, signals: [])
      thread = Thread.new { daemon.run }
      wait_for { Wf::Daemon::Client.running?(env) }
      _, out, = wf(env, "status", cwd: dir)
      assert_includes out, "herdr     not installed\ntmux      not installed\nhooks     none\nagents "
    ensure
      daemon&.stop
      thread&.join(5)
    end
  end

  # A daemon from before cycle multiplexers answers only "herdr": its line
  # is shown as before.
  def test_status_from_a_daemon_without_muxes_shows_its_herdr_line
    original = Wf::Daemon::Server::OPS["status"]
    Wf::Daemon::Server::OPS["status"] = ->(daemon, request) { original.call(daemon, request).except("muxes") }
    with_env do |env, dir|
      with_daemon(env) do
        _, out, = wf(env, "status", cwd: dir)
        assert_includes out, "\nherdr     up\nhooks     none\nagents "
      end
    end
  ensure
    Wf::Daemon::Server::OPS["status"] = original
  end

  def test_status_works_outside_any_repository
    with_env do |env, dir|
      Dir.mkdir(nowhere = File.join(dir, "nowhere"))
      with_daemon(env) do
        code, out, err = wf(env, "status", cwd: nowhere)
        assert_equal 0, code, err
        assert_includes out, "runs      0 live, 0 paused"
      end
    end
  end

  # Inbox hooks 11: one line of every hook's health, read from its state file.
  def test_status_shows_each_hooks_health
    with_env do |env|
      config = Wf::Config.path(env)
      FileUtils.mkdir_p(File.dirname(config))
      tables = %w[github fizzy gitlab].map { |n| %([hooks.#{n}]\nadapter = "a"\nwhitelist = ["o"]\n) }
      File.write(config, tables.join)
      dir = Wf::Hooks::State.dir(env)
      FileUtils.mkdir_p(dir)
      since = Time.now.utc - 60
      File.write(File.join(dir, "github.json"),
                 JSON.generate("last_poll" => Time.now.utc.iso8601, "not_forwarded" => { "r-1:1@a" => "no repo for a" }))
      File.write(File.join(dir, "fizzy.json"),
                 JSON.generate("error" => "exit 1: not authenticated", "failing_since" => since.iso8601))
      with_daemon(env) do
        code, out, err = wf(env, "status")
        assert_equal 0, code, err
        assert_includes out, "\nhooks     github ok, fizzy failing since #{since.localtime.strftime("%H:%M")}, " \
                             "gitlab never polled\nagents "
      end

      File.write(config, "[hooks.github]\nadapter = \"a\"\nwhitelist = []\n")
      with_daemon(env) do
        _, out, = wf(env, "status")
        assert_includes out, "\nhooks     config error (wf hooks says what)\n"
      end
    end
  end

  def test_start_runs_the_installed_unit_and_waits_for_the_daemon
    with_env do |env|
      unit = File.join(env["HOME"], ".config", "systemd", "user", "wf-daemon.service")
      FileUtils.mkdir_p(File.dirname(unit))
      File.write(unit, "[Service]\n")
      calls = []
      started = nil
      run = lambda do |*argv|
        next ["", "", Status.new(true)] if argv.last == "show-environment"
        calls << argv
        started = start_daemon(env)
        ["", "", Status.new(true)]
      end
      code, out, err = wf(env, "start", run: run)
      assert_equal 0, code, err
      assert_equal [%w[systemctl --user start wf-daemon.service]], calls
      assert_equal "wf: the daemon is running (wf #{Wf::VERSION}, pid #{Process.pid})\n", out

      code, out, = wf(env, "start", run: run)
      assert_equal 0, code
      assert_equal "wf: the daemon is already running (wf #{Wf::VERSION}, pid #{Process.pid})\n", out
      assert_equal 1, calls.size
    ensure
      started&.first&.stop
      started&.last&.join(5)
    end
  end

  # systemd is a user manager with no unit in this test's HOME, not the
  # machine's, whose own wf-daemon unit would send start through systemctl.
  def test_start_without_a_unit_starts_a_detached_daemon_that_status_finds
    with_env do |env|
      run = ->(*argv) { argv.last == "show-environment" ? ["", "", Status.new(true)] : flunk("ran #{argv}") }
      code, out, err = wf(env, "start", run: run)
      paths = Wf::Daemon::Paths.new(env)
      pid = JSON.parse(File.read(paths.json))["pid"]
      assert_equal 0, code, err
      refute_equal Process.pid, pid
      assert_equal "wf: the daemon is running (wf #{Wf::VERSION}, pid #{pid})\n", out
      code, out, = wf(env, "status")
      assert_equal 0, code
      assert_includes out, "pid #{pid}"
      assert_includes out, "herdr     not installed\n", "a spawned test daemon never asks the machine's herdr"
    ensure
      if pid
        Process.kill("TERM", pid)
        wait_for { !Wf::Daemon.lock_held?(paths.lock) }
        refute File.exist?(paths.socket)
      end
    end
  end

  def test_a_subcommand_not_built_yet_says_so
    with_env do |env|
      code, _, err = wf(env, "frob")
      assert_equal 64, code
      assert_equal "wf daemon frob: not built yet\n", err
    end
  end

  def test_no_subcommand_prints_the_usage_block
    with_env do |env|
      code, _, err = wf(env)
      assert_equal 64, code
      assert_includes err, "wf daemon status"
      assert_includes err, "wf daemon start"
    end
  end

  def test_the_machine_stores_qualify_every_run
    with_env do |env, dir|
      noted_run(env, dir, "alpha", "r-aaaa")
      noted_run(env, dir, "beta", "r-bbbb")
      stores = Wf::Stores.machine(env: env, clock: Wf::FakeClock.new)
      assert_equal %w[r-aaaa@alpha r-bbbb@beta], stores.runs.sort
      assert_equal "fix", Wf::Signatures.project(stores.events("r-bbbb@beta")).workflow
    end
  end
end
