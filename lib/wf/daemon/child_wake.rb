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
            @previous = Signal.trap("CHLD") { |signo| notify(signo) } if @pipes.empty?
            @pipes = [*@pipes, io].freeze
          end
        end

        def remove(io)
          @mutex.synchronize do
            next unless @pipes.include?(io)

            @pipes = (@pipes - [io]).freeze
            Signal.trap("CHLD", @previous || "DEFAULT") if @pipes.empty?
          end
        end

        private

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
