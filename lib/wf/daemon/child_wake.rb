# frozen_string_literal: true

module Wf
  class Daemon
    # SIGCHLD wakes each serving daemon's loop (its wake pipe), so a child
    # that exits is reaped at once rather than at the next Server::TICK. The
    # trap is the process's, shared by every daemon serving in it (tests run
    # several in one process): the first #add installs it, the last #remove
    # puts back the handler that was there before, which the trap also calls.
    #
    # Any child's exit wakes the loop, Open3's and git's among them; the reap
    # waits only for the daemon's own children, by pid, so those are left to
    # whoever waits for them. The handler only writes a byte to each pipe,
    # without blocking (a full pipe already wakes the loop) and takes no lock.
    module ChildWake
      @mutex = Mutex.new
      @pipes = [].freeze
      @previous = nil

      class << self
        def add(io)
          @mutex.synchronize do
            install if @pipes.empty?
            @pipes = [*@pipes, io].freeze
          end
        end

        def remove(io)
          @mutex.synchronize do
            next unless @pipes.include?(io)

            @pipes = (@pipes - [io]).freeze
            next unless @pipes.empty?

            Signal.trap("CHLD", @previous || "DEFAULT")
            @previous = nil
          end
        end

        private

        # The handler before ours is known before ours goes in, so a CHLD the
        # moment it does is passed on to the right one. Taking it out puts
        # SYSTEM_DEFAULT in for that instant, which drops a CHLD then; the
        # loop still reaps it at the next Server::TICK.
        def install
          @previous = Signal.trap("CHLD", "SYSTEM_DEFAULT")
          Signal.trap("CHLD") { |signo| notify(signo) }
        end

        def notify(signo)
          @pipes.each do |w|
            w.write_nonblock(".", exception: false)
          rescue IOError, SystemCallError
            nil # a pipe closed under us: its daemon is gone
          end
          return unless @previous.respond_to?(:call)

          @previous.arity.zero? ? @previous.call : @previous.call(signo)
        end
      end
    end
  end
end
