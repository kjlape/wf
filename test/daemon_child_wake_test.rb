# frozen_string_literal: true

require "test_helper"
require "timeout"

# SIGCHLD wakes a serving daemon's loop; the trap is shared by the daemons
# serving in one process and puts back the handler that was there before.
class DaemonChildWakeTest < Minitest::Test
  def setup
    @seen = Queue.new
    @previous = proc { @seen << :previous }
    @original = Signal.trap("CHLD", @previous)
    @pipes = Array.new(2) { IO.pipe }
  end

  def teardown
    @pipes.each do |r, w|
      Wf::Daemon::ChildWake.remove(w)
      [r, w].each { |io| io.close unless io.closed? }
    end
    Signal.trap("CHLD", @original || "DEFAULT")
  end

  def exit_a_child = Process.wait(Process.spawn("true"))
  def woken?(read) = read.wait_readable(2) && read.read_nonblock(64, exception: false).is_a?(String)

  def test_a_childs_exit_wakes_every_daemon_and_still_reaches_the_previous_handler
    @pipes.each { |_r, w| Wf::Daemon::ChildWake.add(w) }
    exit_a_child
    @pipes.each { |r, _w| assert woken?(r) }
    assert_equal :previous, Timeout.timeout(2) { @seen.pop }
  end

  def test_the_last_daemon_out_puts_the_previous_handler_back
    @pipes.each { |_r, w| Wf::Daemon::ChildWake.add(w) }
    Wf::Daemon::ChildWake.remove(@pipes.first.last)
    exit_a_child
    assert woken?(@pipes.last.first), "the daemon still serving is woken"

    Wf::Daemon::ChildWake.remove(@pipes.last.last)
    handler = Signal.trap("CHLD", "DEFAULT")
    Signal.trap("CHLD", handler)
    assert_same @previous, handler
  end

  # A CHLD the moment the trap is in place, before Signal.trap has even
  # returned, still reaches the handler that was there before: the stubbed
  # trap runs the new handler as soon as it installs it.
  def test_a_child_exiting_as_the_trap_goes_in_reaches_the_previous_handler
    trap = Signal.method(:trap)
    Signal.singleton_class.send(:define_method, :trap) do |sig, *cmd, &block|
      trap.call(sig, *cmd, &block).tap { block&.call(Signal.list["CHLD"]) }
    end
    Wf::Daemon::ChildWake.add(@pipes.first.last)
    assert_equal :previous, @seen.pop(timeout: 0), "the previous handler is called"
  ensure
    Signal.singleton_class.send(:define_method, :trap, trap)
  end

  # Ruby's own handlers, given as strings, are put back too. IGNORE makes the
  # kernel reap every child itself, which would break the other tests' waits,
  # so it is set only for the add and remove and no child is spawned under it.
  def test_the_last_daemon_out_puts_a_string_handler_back
    %w[IGNORE SYSTEM_DEFAULT DEFAULT].each do |previous|
      Signal.trap("CHLD", previous)
      Wf::Daemon::ChildWake.add(@pipes.first.last)
      Wf::Daemon::ChildWake.remove(@pipes.first.last)
      assert_equal previous, Signal.trap("CHLD", @previous)
    ensure
      Signal.trap("CHLD", @previous)
    end
  end

  def test_a_closed_pipe_does_not_break_the_handler
    read, write = @pipes.first
    Wf::Daemon::ChildWake.add(write)
    Wf::Daemon::ChildWake.add(@pipes.last.last)
    read.close
    exit_a_child
    assert woken?(@pipes.last.first)
  end
end
