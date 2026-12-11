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

  # A daemon child's: a stray SIGUSR1 does nothing, where its default action
  # would kill the runner.
  def test_a_deaf_signal_is_trapped_and_asks_nothing
    flag = Wf::DetachSignal.new(deaf: true).install
    Process.kill("USR1", Process.pid)
    sleep 0.05
    assert_nil flag.request
  ensure
    flag&.restore
  end

  # Cycle detach 08: Ctrl-\ in the run's terminal is SIGQUIT, trapped only
  # by a runner whose terminal can send it.
  def test_sigquit_asks_via_the_key_when_the_key_is_trapped
    flag = Wf::DetachSignal.new(Wf::DetachSignal.signals(key: true)).install
    Process.kill("QUIT", Process.pid)
    wait_for { flag.request }
    assert_equal({ by: "owner", via: "key" }, flag.request)
  ensure
    flag&.restore
  end

  def test_without_the_key_sigquit_is_left_alone
    assert_equal({ "USR1" => "command" }, Wf::DetachSignal.signals(key: false))
    assert_equal({ "USR1" => "command", "QUIT" => "key" }, Wf::DetachSignal.signals(key: true))
  end

  def test_restore_puts_back_sigquit
    before = Signal.trap("QUIT", "SYSTEM_DEFAULT")
    Signal.trap("QUIT", before)
    Wf::DetachSignal.new(Wf::DetachSignal.signals(key: true)).install.restore
    assert_equal before, Signal.trap("QUIT", before)
  end

  # While the runner hands the run over, Ctrl-C is noted rather than raised,
  # however often it is pressed; freed, it raises Interrupt again.
  def test_ctrl_c_is_noted_while_interrupts_are_held
    flag = Wf::DetachSignal.new
    before = Signal.trap("INT", "SYSTEM_DEFAULT")
    Signal.trap("INT", before)
    flag.hold_interrupts
    refute flag.interrupted?
    3.times { Process.kill("INT", Process.pid) }
    wait_for { flag.interrupted? }
    assert flag.interrupted?
    flag.hold_interrupts
    refute flag.interrupted?, "a new handover starts afresh"
    flag.free_interrupts
    assert_equal before, Signal.trap("INT", before)
  ensure
    flag&.free_interrupts
  end

  # The first Ctrl-C while interrupts are held is told, at once and off the
  # trap (where a Mutex can't be locked); later ones are not, nor any once
  # #interrupts_settled.
  def test_the_first_held_ctrl_c_is_told_once
    told = Queue.new
    lock = Mutex.new
    flag = Wf::DetachSignal.new
    flag.hold_interrupts { lock.synchronize { told << :first } }
    3.times do
      Process.kill("INT", Process.pid)
      sleep 0.01
    end
    assert_equal :first, told.pop(timeout: 5)
    flag.interrupts_settled
    flag.hold_interrupts { told << :second }
    flag.interrupts_settled
    Process.kill("INT", Process.pid)
    wait_for { flag.interrupted? }
    sleep 0.05
    assert_empty told
  ensure
    flag&.free_interrupts
  end

  # Settled, what the listener was saying has been said.
  def test_a_held_ctrl_c_being_told_is_waited_for
    flag = Wf::DetachSignal.new
    said = false
    flag.hold_interrupts do
      sleep 0.1
      said = true
    end
    Process.kill("INT", Process.pid)
    wait_for { flag.interrupted? }
    flag.interrupts_settled
    assert said
  ensure
    flag&.free_interrupts
  end

  # Subprocess spares the commands wf runs from Ctrl-\ only while this
  # runner traps it: never a daemon child's, and still one's whose handover
  # was refused (#clear!).
  def test_only_a_runner_that_traps_the_key_spares_its_subprocesses
    quit_trapped = -> { Wf::Subprocess.instance_variable_get(:@quit_trapped) ? true : false }
    child = Wf::DetachSignal.new(Wf::DetachSignal.signals(key: false), deaf: true).install
    refute quit_trapped.call
    child.restore
    terminal = Wf::DetachSignal.new(Wf::DetachSignal.signals(key: true)).install
    terminal.hold_interrupts
    terminal.clear!
    terminal.free_interrupts
    assert quit_trapped.call
    terminal.restore
    refute quit_trapped.call
  ensure
    [child, terminal].each { |s| s&.restore }
  end

  # The first ask is told to the listener, off the trap, once.
  def test_the_first_ask_is_told_to_the_listener
    told = Queue.new
    flag = Wf::DetachSignal.new(Wf::DetachSignal.signals(key: true))
    flag.on_ask = ->(via) { told << via }
    flag.install
    2.times { Process.kill("QUIT", Process.pid) }
    assert_equal "key", told.pop(timeout: 5)
    sleep 0.05
    assert_empty told
  ensure
    flag&.restore
  end
end
