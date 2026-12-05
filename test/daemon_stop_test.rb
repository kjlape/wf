# frozen_string_literal: true

require "test_helper"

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

  # A daemon in a thread; children: what it says it holds (05's children).
  def start_daemon(env, children: 0)
    daemon = Wf::Daemon.new(env: env, out: StringIO.new, signals: [])
    held = children
    daemon.define_singleton_method(:children) { held.is_a?(Proc) ? held.call : held }
    thread = Thread.new { daemon.run }
    wait_for { Wf::Daemon::Client.running?(env) }
    [daemon, thread]
  end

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

  def daemon_wf(env, *args, clock: Wf::Clock.new)
    out = StringIO.new
    err = StringIO.new
    code = Wf::CLI.start(["daemon", *args], env: env, cwd: Dir.tmpdir, out: out, err: err, clock: clock)
    [code, out.string, err.string]
  end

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
      assert_equal 0, thread.join(5)&.value
    ensure
      stop_daemon(daemon, thread)
    end
  end
end
