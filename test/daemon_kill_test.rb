# frozen_string_literal: true

require "test_helper"

# Cycle daemon 09, D6: Daemon::Kill.run kills a run as a crash would: the
# runner found by its lock, and the process group of each script it runs.
# Every process signalled here is one this test spawned.
class DaemonKillTest < Minitest::Test
  include WfTestHelpers

  RUN = "r-0001"
  LIB = File.expand_path("../lib", __dir__)

  # A runner stand-in: holds the run's lock as a runner does, starts a script
  # in its own process group, says the script's pid, then waits.
  STAND_IN = <<~RUBY
    require "wf"
    store = Wf::Store.new(ARGV[0], clock: Wf::Clock.new)
    store.hold_run(ARGV[1]) do
      pid = Process.spawn("sh", "-c", "sleep 60; true", pgroup: true)
      $stdout.puts pid
      $stdout.flush
      Process.wait(pid)
    end
  RUBY

  def gone?(pid)
    Process.kill(0, pid)
    false
  rescue Errno::ESRCH
    true
  end

  def cleanup(script, runner)
    Process.kill("KILL", -script) if script&.positive?
  rescue Errno::ESRCH
    nil
  ensure
    begin
      Process.kill("KILL", runner) if runner
      Process.wait(runner) if runner
    rescue Errno::ESRCH, Errno::ECHILD
      nil
    end
  end

  def wait_for(seconds = 10)
    deadline = Time.now + seconds
    until yield
      raise "timed out" if Time.now > deadline

      sleep 0.02
    end
  end

  def test_kills_the_runner_and_its_scripts_group
    with_tmp do |tmp|
      store = Wf::Store.new(File.join(tmp, ".wf"), clock: Wf::FakeClock.new)
      r, w = IO.pipe
      runner = Process.spawn(RbConfig.ruby, "-I", LIB, "-e", STAND_IN, store.root, RUN, out: w)
      w.close
      script = r.gets.to_i
      assert store.live?(RUN)

      assert_equal runner, Wf::Daemon::Kill.run(store, RUN)
      _, status = Process.wait2(runner)
      assert_equal "KILL", Signal.signame(status.termsig)
      wait_for { gone?(-script) }
      refute store.live?(RUN)
    ensure
      cleanup(script, runner)
      r&.close
    end
  end

  def test_a_run_nobody_holds_is_left_alone
    with_tmp do |tmp|
      store = Wf::Store.new(File.join(tmp, ".wf"), clock: Wf::FakeClock.new)
      FileUtils.mkdir_p(File.dirname(store.run_lock_path(RUN)))
      File.write(store.run_lock_path(RUN), "1 #{RUN}\n")
      sent = []
      assert_nil Wf::Daemon::Kill.run(store, RUN, kill: ->(*a) { sent << a })
      assert_empty sent
    end
  end

  def test_without_proc_only_the_runner_is_killed_and_never_this_process
    with_tmp do |tmp|
      store = Wf::Store.new(File.join(tmp, ".wf"), clock: Wf::FakeClock.new)
      sent = []
      store.hold_run(RUN) do
        File.write(store.run_lock_path(RUN), "4242 #{RUN}\n")
        assert_equal 4242, Wf::Daemon::Kill.run(store, RUN, kill: ->(*a) { sent << a }, proc_dir: File.join(tmp, "none"))
        assert_equal [[:STOP, 4242], [:KILL, 4242]], sent
        File.write(store.run_lock_path(RUN), "#{Process.pid} #{RUN}\n")
        assert_nil Wf::Daemon::Kill.run(store, RUN, kill: ->(*a) { sent << a })
        assert_equal 2, sent.size
      end
    end
  end
end
