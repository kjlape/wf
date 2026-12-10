# frozen_string_literal: true

module Wf
  # The detach request (cycle detach, overview Q1): a runner's trap for the
  # signal `wf detach` sends sets a flag, and nothing else. The runner reads
  # it at the safe points where it reads the stop flag
  # (Runner#detach_if_asked!), so the handover runs in the runner's own
  # code, never in a signal handler. A sibling of Daemon::StopFlag: #request
  # answers what was asked, or nil.
  class DetachSignal
    # signal => how the owner asked (run.detached's via). Slice 08 adds the
    # terminal's key.
    SIGNALS = { "USR1" => "command" }.freeze

    def initialize(signals = SIGNALS)
      @signals = signals
      @previous = {}
      @via = nil
    end

    # Traps each signal; returns self.
    def install
      @signals.each { |sig, via| @previous[sig] = Signal.trap(sig) { asked!(via) } }
      self
    end

    # Puts back the handlers install replaced.
    def restore
      @previous.each { |sig, handler| Signal.trap(sig, handler || "DEFAULT") }
      @previous = {}
    end

    # What the trap does. A second ask changes nothing.
    def asked!(via)
      @via ||= via
    end

    # {by:, via:} once asked, else nil.
    def request = @via && { by: "owner", via: @via }

    def clear! = @via = nil
  end
end
