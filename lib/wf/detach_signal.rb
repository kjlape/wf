# frozen_string_literal: true

require_relative "subprocess"

module Wf
  # The detach request (cycle detach, overview Q1): a runner's trap for the
  # signal `wf detach` sends sets a flag, and nothing else. The runner reads
  # it at the safe points where it reads the stop flag
  # (Runner#detach_if_asked!), so the handover runs in the runner's own
  # code, never in a signal handler. A sibling of Daemon::StopFlag: #request
  # answers what was asked, or nil. A listener (#on_ask=) hears of the first
  # ask on a thread of its own, never in the trap.
  class DetachSignal
    # signal => how the owner asked (run.detached's via).
    SIGNALS = { "USR1" => "command" }.freeze
    # Ctrl-\ in the run's own terminal (slice 08): the terminal driver sends
    # SIGQUIT to its foreground process group; no raw mode.
    KEY = { "QUIT" => "key" }.freeze

    # The signals a runner traps: the key's only when its terminal can send
    # it (a terminal runner on a tty, never a daemon child).
    def self.signals(key:) = key ? SIGNALS.merge(KEY) : SIGNALS

    # Called with via, on a thread of its own, the first time the owner asks.
    attr_writer :on_ask

    # deaf: a daemon child's, which can't be detached: the signals are
    # trapped, so a stray one doesn't kill the runner, and ask nothing.
    def initialize(signals = SIGNALS, deaf: false)
      @signals = signals
      @deaf = deaf
      @previous = {}
      @via = nil
      @on_ask = nil
      @int = nil # [the handler #hold_interrupts replaced], while they are held
      @interrupted = false
      @on_interrupt = nil # what #hold_interrupts was given
      @telling = nil # the thread it runs on, once it does
    end

    # Traps each signal; returns self.
    def install
      Subprocess.quit_trapped = true if @signals.key?("QUIT")
      @signals.each { |sig, via| @previous[sig] = Signal.trap(sig) { tell(via) if asked!(via) } }
      self
    end

    # Puts back the handlers install replaced, as the runner's process is
    # about to exit. Interrupts still held are then ignored: a last Ctrl-C
    # would make the exit status a signal's, or print a traceback.
    def restore
      Signal.trap("INT", "IGNORE") if @int
      @previous.each { |sig, handler| Signal.trap(sig, handler || "DEFAULT") }
      Subprocess.quit_trapped = false if @previous.key?("QUIT")
      @previous = {}
    end

    # From when the runner lets the run go until it is the daemon's or this
    # process's again, Ctrl-C (SIGINT) is noted instead of raised, so the
    # handover is finished first. Held until #free_interrupts. The block is
    # called, on a thread of its own, for the first Ctrl-C until
    # #interrupts_settled.
    def hold_interrupts(&on_interrupt)
      @interrupted = false
      @on_interrupt = on_interrupt
      @int ||= [Signal.trap("INT") { interrupt! }]
    end

    # The block #hold_interrupts was given is not called from here on, and
    # has returned if it was.
    def interrupts_settled
      @on_interrupt = nil
      @telling&.join
    end

    def holding_interrupts? = !@int.nil?

    # Whether Ctrl-C was pressed since interrupts were held.
    def interrupted? = @interrupted

    # Ctrl-C raises Interrupt again.
    def free_interrupts
      handler, = @int || return
      Signal.trap("INT", handler || "DEFAULT")
      @int = nil
    end

    # What the trap does; true for the first ask. A second ask changes
    # nothing.
    def asked!(via)
      return false if @via || @deaf

      @via = via
      true
    end

    # {by:, via:} once asked, else nil.
    def request = @via && { by: "owner", via: @via }

    def clear! = @via = nil

    private

    # What the trap held interrupts have does.
    def interrupt!
      return if @interrupted

      @interrupted = true
      listener = @on_interrupt and @telling = off_the_trap { listener.call }
    end

    def tell(via)
      listener = @on_ask and off_the_trap { listener.call(via) }
    end

    # A trap can lock nothing; a listener may read files and print.
    def off_the_trap
      Thread.new do
        yield
      rescue StandardError
        nil
      end
    end
  end
end
