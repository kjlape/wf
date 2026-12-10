# frozen_string_literal: true

require "test_helper"

# Cycle detach 02 (overview Q1): a runner traps SIGUSR1, and the trap only
# sets a flag the runner reads at its safe points. Every signal here is sent
# to this test's own process, and its traps are put back.
class DetachSignalTest < Minitest::Test
  include WfTestHelpers

  def with_signal
    flag = Wf::DetachSignal.new.install
    yield flag
  ensure
    flag&.restore
  end

  def wait_for(seconds = 5)
    deadline = Time.now + seconds
    sleep 0.01 until yield || Time.now > deadline
  end

  def test_no_signal_is_no_request
    with_signal { |flag| assert_nil flag.request }
  end

  def test_sigusr1_asks_the_runner_to_detach_via_the_command
    with_signal do |flag|
      Process.kill("USR1", Process.pid)
      wait_for { flag.request }
      assert_equal({ by: "owner", via: "command" }, flag.request)
    end
  end

  # The handler does nothing else: it writes no output, opens no file and
  # takes no lock; the runner acts on the flag at its safe points.
  def test_the_trap_only_sets_the_flag
    with_tmp do |tmp|
      with_signal do |flag|
        out, err = capture_io do
          Dir.chdir(tmp) do
            Process.kill("USR1", Process.pid)
            wait_for { flag.request }
          end
        end
        assert_equal ["", ""], [out, err]
        assert_empty Dir.children(tmp)
        assert_equal({ by: "owner", via: "command" }, flag.request)
      end
    end
  end

  def test_a_second_signal_changes_nothing
    with_signal do |flag|
      flag.asked!("key")
      Process.kill("USR1", Process.pid)
      sleep 0.05
      assert_equal "key", flag.request[:via]
    end
  end

  def test_clear_forgets_the_request
    with_signal do |flag|
      flag.asked!("command")
      flag.clear!
      assert_nil flag.request
    end
  end

  def test_restore_puts_back_the_previous_handler
    before = Signal.trap("USR1", "SYSTEM_DEFAULT")
    Signal.trap("USR1", before)
    Wf::DetachSignal.new.install.restore
    after = Signal.trap("USR1", before)
    assert_equal before, after
  end
end
