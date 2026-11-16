# frozen_string_literal: true

module Wf
  # The only place wf reads the wall clock or sleeps. Everything else takes a
  # clock by injection so tests can replace it.
  class Clock
    def now = Time.now.utc
    def sleep(seconds) = Kernel.sleep(seconds)
  end

  # A clock that never sleeps. Each sleep advances time and then notifies the
  # tick listeners, which is how the fake adapter plays one action per poll.
  class FakeClock
    def initialize(start = Time.utc(2026, 11, 16, 22, 0, 0))
      @now = start
      @listeners = []
    end

    def now = @now

    def on_tick(&block)
      @listeners << block
    end

    def sleep(seconds)
      @now += seconds
      @listeners.each(&:call)
    end
  end
end
