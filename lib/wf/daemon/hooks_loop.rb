# frozen_string_literal: true

module Wf
  class Daemon
    # Inbox hooks 10 (P5, P8): while the daemon runs, each configured hook
    # gets a thread of its own that runs a pass (Hooks::Pass) and sleeps,
    # so a slow adapter holds up neither the daemon's tick nor another hook.
    # 30s between passes; after a failed one (Hooks::Failed) 60s, 120s, 240s,
    # then the cap, 300s; one pass that ends returns to 30s. A question the
    # adapter refuses is not a failure (02b): no back-off, and its reasons
    # are logged only when they change. The config and the owner key are
    # read once, at start: config changes take effect on a restart. The pass
    # holds the hook's state lock (P4), so a `wf hooks poll` meanwhile waits
    # for it, and it for the poll.
    class HooksLoop
      # How long #stop lets a pass under way finish before it lets it go.
      GRACE = 5

      # A sleep #wake ends early, for every thread sleeping in it.
      class Sleeper
        def initialize
          @mutex = Mutex.new
          @woken = ConditionVariable.new
          @awake = false
        end

        def sleep(seconds)
          @mutex.synchronize { @woken.wait(@mutex, seconds) unless @awake }
        end

        def wake = @mutex.synchronize { @awake = true; @woken.broadcast }
      end

      # daemon: its env and clock are the passes'. out: the daemon's log.
      def initialize(daemon, out:, interval: 30, cap: 300, sleeper: Sleeper.new, grace: GRACE)
        @daemon = daemon
        @out = out
        @interval = interval
        @cap = cap
        @sleeper = sleeper
        @grace = grace
        @threads = []
        @stopping = false
        @failures = Hash.new(0) # hook name => its failed passes in a row
        @refused = Hash.new([]) # hook name => its last pass's reasons for not forwarding
      end

      # The threads still going.
      def running = @threads.count(&:alive?)

      # A thread per hook; none when no hook is configured, the config can't
      # be read, or there is no owner key to send the owner's questions by.
      def start
        hooks = Config.load(@daemon.env).hooks
        return if hooks.empty?

        key = OwnerKey.load(OwnerKey.dir(@daemon.env)) or return say("no owner key; run wf owner init")
        @threads = hooks.map { |hook| Thread.new { watch(hook, key) } }
      rescue StandardError => e # an unreadable file among them: the daemon starts all the same
        say "not started: #{e.message.delete_prefix("wf: ")}"
      end

      # The daemon is going down: sleeping threads end at once; a pass under
      # way gets the grace to finish, then is let go and its adapter ended
      # (Call), so none runs on beside the next daemon's pass. What such a
      # pass did is not in the hook's state; the key embedded in each remote
      # item keeps the next from making a second one.
      def stop
        @stopping = true
        @sleeper.wake
        join(@grace)
        @threads.each(&:kill)
        join(Hooks::Call::KILL_GRACE + 1)
      end

      private

      # Waits for the threads to end, seconds at most for all of them.
      def join(seconds)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
        @threads.each { |t| t.join([deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC), 0].max) }
      end

      # A hook's passes until the daemon stops.
      def watch(hook, key)
        @sleeper.sleep(pass(hook, key)) until @stopping
      end

      # One pass; the seconds until the next. Any other error is taken as
      # Failed is, so it does not end the hook's thread.
      def pass(hook, key)
        pass = Hooks::Pass.new(hook, env: @daemon.env, clock: @daemon.clock, key: key).run
        say "#{hook.name} ok again" if @failures[hook.name].positive?
        @failures[hook.name] = 0
        refused(hook, pass.not_forwarded.sort)
        say "#{hook.name} #{did(pass)}" unless did(pass).empty?
        @interval
      rescue StandardError => e
        delay = [@interval * (2**(@failures[hook.name] += 1)), @cap].min
        say "#{hook.name} failing: #{e.message.lines.first.to_s.strip} (next try in #{delay}s)"
        delay
      end

      # What a pass did, as "forwarded 1"; empty for an idle pass.
      def did(pass) = { "forwarded" => pass.forwarded }.select { |_, n| n.positive? }.map { |what, n| "#{what} #{n}" }.join(", ")

      # Logs the reasons questions were not forwarded when they differ from
      # the last pass's.
      def refused(hook, reasons)
        say "#{hook.name} not forwarded: #{reasons.join(", ")}" if reasons != @refused[hook.name] && reasons.any?
        @refused[hook.name] = reasons
      end

      def say(line) = @out.puts("wf: hooks: #{line}")
    end
  end
end
