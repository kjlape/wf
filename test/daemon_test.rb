# frozen_string_literal: true

require "test_helper"

# Cycle daemon 01: one daemon per user, found by its lock, answering one JSON
# request per connection on its socket (D2, D3).
class DaemonTest < Minitest::Test
  include WfTestHelpers

  # A short prefix: a unix socket path is limited to 107 bytes.
  def with_env
    Dir.mktmpdir("wfd") do |dir|
      yield({ "XDG_STATE_HOME" => File.realpath(dir), "HOME" => File.realpath(dir) })
    end
  end

  # Runs a daemon in a thread until the block returns, then stops it.
  # herdr_up: the probe recovery and status ask (by default test_helper's,
  # herdr not installed).
  def with_daemon(env, herdr_up: nil, **options)
    out = StringIO.new
    daemon = Wf::Daemon.new(env: env, out: out, signals: [], herdr_up: herdr_up, **options)
    thread = Thread.new { daemon.run }
    wait_for { Wf::Daemon::Client.running?(env) }
    yield daemon, out
  ensure
    daemon&.stop
    thread&.join(5)
  end

  def wait_for(seconds = 5)
    deadline = Time.now + seconds
    until yield
      raise "timed out" if Time.now > deadline

      sleep 0.02
    end
  end

  def lock_held?(path)
    File.open(path, File::RDONLY) do |f|
      got = f.flock(File::LOCK_SH | File::LOCK_NB)
      f.flock(File::LOCK_UN) if got
      !got
    end
  end

  def test_paths_live_under_the_state_home_in_a_private_dir
    with_env do |env|
      paths = Wf::Daemon::Paths.new(env)
      d = File.join(env["XDG_STATE_HOME"], "wf", "daemon")
      assert_equal d, paths.dir
      assert_equal File.join(d, "daemon.lock"), paths.lock
      assert_equal File.join(d, "daemon.json"), paths.json
      assert_equal File.join(d, "daemon.sock"), paths.socket
      assert_equal File.join(d, "daemon.log"), paths.log
      assert_equal File.join(d, "held"), paths.held_dir
      assert_equal File.join(d, "logs"), paths.logs_dir
      assert_equal File.join(d, "stop.json"), paths.stop
      paths.prepare!
      assert_equal 0o700, File.stat(d).mode & 0o777
    end
  end

  def test_paths_take_an_explicit_dir_in_place_of_the_state_home
    with_env do |env|
      staged = File.join(env["XDG_STATE_HOME"], "staged")
      paths = Wf::Daemon::Paths.new(env, dir: staged)
      assert_equal staged, paths.dir
      assert_equal File.join(staged, "stop.json"), paths.stop
    end
  end

  def test_a_socket_path_over_107_bytes_is_refused_by_name
    with_env do |env|
      deep = File.join(env["XDG_STATE_HOME"], "x" * 120)
      paths = Wf::Daemon::Paths.new(env.merge("XDG_STATE_HOME" => deep))
      e = assert_raises(Wf::Daemon::Error) { paths.prepare! }
      assert_includes e.message, paths.socket
      assert_equal 1, Wf::Daemon.new(env: env.merge("XDG_STATE_HOME" => deep), out: StringIO.new, signals: []).run
    end
  end

  def test_the_daemon_holds_its_lock_writes_its_json_and_answers_status
    with_env do |env|
      paths = Wf::Daemon::Paths.new(env)
      with_daemon(env) do
        assert lock_held?(paths.lock)
        info = JSON.parse(File.read(paths.json))
        assert_equal Process.pid, info["pid"]
        assert_equal Wf::VERSION, info["version"]
        assert_equal Wf.version_line, info["version_line"]
        assert info["started_at"]
        assert_equal 0o600, File.stat(paths.socket).mode & 0o777

        answer = Wf::Daemon::Client.request(env, { "op" => "status" })
        assert_equal true, answer["ok"]
        assert_equal Process.pid, answer["pid"]
        assert_equal Wf::VERSION, answer["version"]
        assert_equal info["started_at"], answer["started_at"]
        assert_equal "not installed", answer["herdr"]
        assert_nil answer["stopping"]
        assert_equal [], answer["held"]
      end
    end
  end

  # Recovery had nothing to wait for (no run needing herdr): status asks
  # herdr itself, so a planned reboot still reads "herdr up".
  def test_status_asks_herdr_when_recovery_did_not
    with_env do |env|
      { true => "up", false => "unreachable" }.each do |answer, said|
        with_daemon(env, herdr_up: ->(_env) { answer }) do
          assert_equal said, Wf::Daemon::Client.request(env, { "op" => "status" })["herdr"]
        end
      end
      garbled = ->(_env) { raise Wf::Adapter::Error, "herdr status: unparseable output" }
      with_daemon(env, herdr_up: garbled) do
        assert_equal "unreachable", Wf::Daemon::Client.request(env, { "op" => "status" })["herdr"]
      end
    end
  end

  # Cycle multiplexers 04 (D6, D19): one answer per registered multiplexer,
  # in registry order; "herdr" is kept for older clients, equal to
  # muxes["herdr"].
  def test_status_answers_every_mux_and_keeps_herdr
    with_env do |env|
      health = { tmux: ->(_env) { "installed (3.7b)" } }
      with_daemon(env, herdr_up: ->(_env) { true }, mux_health: health) do
        answer = Wf::Daemon::Client.request(env, { "op" => "status" })
        assert_equal({ "herdr" => "up", "tmux" => "installed (3.7b)" }, answer["muxes"])
        assert_equal Wf::Muxes::KINDS.keys.map(&:to_s), answer["muxes"].keys
        assert_equal answer["muxes"]["herdr"], answer["herdr"]
      end
      with_daemon(env, mux_health: { herdr: ->(_env) { "unreachable" } }) do
        answer = Wf::Daemon::Client.request(env, { "op" => "status" })
        assert_equal({ "herdr" => "unreachable", "tmux" => "not installed" }, answer["muxes"])
        assert_equal "unreachable", answer["herdr"]
      end
    end
  end

  # A kind the registry names but has no adapter for yet answers so, not
  # "unreachable" (cycle multiplexers 04).
  def test_the_default_probe_of_a_kind_not_built_says_not_built
    with_env do |env|
      assert_equal "not built", Wf::Daemon.default_health(:none_such).call(env)
      assert_equal "not installed", Wf::Daemon.default_health(:herdr).call(env.merge("HERDR_BIN_PATH" => NO_HERDR))
    end
  end

  # Guard: a daemon a test starts without its own probe never asks the
  # machine's multiplexers (test_helper's default says none is installed).
  def test_a_test_daemon_never_asks_the_machines_muxes
    with_env do |env|
      with_daemon(env) do
        answer = Wf::Daemon::Client.request(env, { "op" => "status" })
        assert_equal "not installed", answer["herdr"]
        assert_equal(Wf::Muxes::KINDS.keys.to_h { |k| [k.to_s, "not installed"] }, answer["muxes"])
      end
    end
  end

  # The probe is cached for a few seconds, so the status Client.running?
  # sends (the TUI, every command) does not run herdr each time.
  def test_status_reuses_a_recent_herdr_probe
    probes = 0
    with_env do |env|
      with_daemon(env, herdr_up: ->(_env) { (probes += 1).positive? }) do
        3.times { assert_equal "up", Wf::Daemon::Client.request(env, { "op" => "status" })["herdr"] }
      end
    end
    assert_equal 1, probes
  end

  # A herdr that does not answer does not hold status up past its bound
  # (MuxProbe::WAIT, here mux_probe_wait).
  def test_status_answers_unreachable_when_herdr_hangs
    release = Queue.new
    with_env do |env|
      with_daemon(env, herdr_up: ->(_env) { release.pop }, mux_probe_wait: 0.05) do
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        assert_equal "unreachable", Wf::Daemon::Client.request(env, { "op" => "status" }, timeout: 5)["herdr"]
        assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 0.5
      ensure
        release << true
      end
    end
  end

  def test_a_second_daemon_exits_1_naming_the_first
    with_env do |env|
      with_daemon(env) do
        out = StringIO.new
        assert_equal 1, Wf::Daemon.new(env: env, out: out, signals: []).run
        assert_equal "wf: the daemon is already running (pid #{Process.pid})\n", out.string
        assert Wf::Daemon::Client.running?(env), "the first daemon is untouched"
      end
    end
  end

  # A probe (lock_held?, as `wf daemon start` and `wf daemon status` poll)
  # holds a shared lock for a moment; a daemon starting then waits it out.
  def test_a_probe_of_the_lock_does_not_keep_the_daemon_from_starting
    with_env do |env|
      paths = Wf::Daemon::Paths.new(env).prepare!
      probe = File.open(paths.lock, File::RDWR | File::CREAT, 0o600)
      probe.flock(File::LOCK_SH)
      out = StringIO.new
      daemon = Wf::Daemon.new(env: env, out: out, signals: [])
      thread = Thread.new { daemon.run }
      sleep 0.1
      probe.close
      wait_for { Wf::Daemon::Client.running?(env) || !thread.alive? }
      assert Wf::Daemon::Client.running?(env), out.string
    ensure
      probe&.close unless probe&.closed?
      daemon&.stop
      thread&.join(5)
    end
  end

  def test_stopping_removes_the_socket_and_json_and_frees_the_lock
    with_env do |env|
      paths = Wf::Daemon::Paths.new(env)
      with_daemon(env) { nil }
      refute File.exist?(paths.socket)
      refute File.exist?(paths.json)
      refute lock_held?(paths.lock)
      refute Wf::Daemon::Client.running?(env)
    end
  end

  def test_a_stale_socket_is_replaced
    with_env do |env|
      paths = Wf::Daemon::Paths.new(env)
      paths.prepare!
      File.write(paths.socket, "")
      with_daemon(env) { assert_equal true, Wf::Daemon::Client.request(env, { "op" => "status" })["ok"] }
    end
  end

  def test_an_unknown_op_and_bad_json_are_refused
    with_env do |env|
      with_daemon(env) do
        assert_equal({ "ok" => false, "error" => "unknown op frob" }, Wf::Daemon::Client.request(env, { "op" => "frob" }))
        sock = UNIXSocket.new(Wf::Daemon::Paths.new(env).socket)
        sock.write("not json\n")
        answer = JSON.parse(sock.gets)
        assert_equal false, answer["ok"]
        assert_match(/bad request/, answer["error"])
      ensure
        sock&.close
      end
    end
  end

  def test_the_client_says_down_when_there_is_no_daemon
    with_env do |env|
      refute Wf::Daemon::Client.running?(env)
      assert_raises(Wf::Daemon::Client::Down) { Wf::Daemon::Client.request(env, { "op" => "status" }) }
    end
  end
end
