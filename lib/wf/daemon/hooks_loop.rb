# frozen_string_literal: true

module Wf
  class Daemon
    # Inbox hooks 10 (P5, P8): while the daemon runs, each configured hook
    # gets a thread of its own that runs a pass (Hooks::Pass) and sleeps,
    # so a slow adapter holds up neither the daemon's tick nor another hook.
    # 30s between passes; after a failed one (Hooks::Failed) 60s, 120s, 240s,
    # then the cap, 300s; one pass that ends returns to 30s. A question the
    # adapter refuses is not a failure (02b): no back-off, and its reasons
    # are logged only when they change. The config is read anew for every pass,
    # so somebody taken off a whitelist counts no more from the next one; a
    # hook taken out ends its thread, and one added gets one within 30s. While
    # the config can't be read there is no pass at all. The owner key is read
    # once. The pass holds the hook's state lock (P4), so a `wf hooks poll`
    # meanwhile waits for it, and it for the poll.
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
      # sleeper: the threads' between passes; lookout: between two looks for
      # hooks added.
      def initialize(daemon, out:, interval: 30, cap: 300, sleeper: Sleeper.new, lookout: Sleeper.new, grace: GRACE)
        @daemon = daemon
        @out = out
        @interval = interval
        @cap = cap
        @sleeper = sleeper
        @lookout = lookout
        @grace = grace
        @threads = {} # hook name => its thread
        @mutex = Mutex.new # for @threads, @stopping and @troubles
        @stopping = false
        @troubles = {} # what keeps every hook from its passes, as last logged
        @failures = Hash.new(0) # hook name => its failed passes in a row
        @refused = Hash.new([]) # hook name => its last pass's reasons for not forwarding
      end

      # The hooks' threads still going.
      def running = @threads.values.count(&:alive?)

      # A thread per hook, and one that looks for hooks added. Nothing that is
      # wrong with the config or the owner key keeps the daemon from starting.
      def start
        look
        @looking = Thread.new do
          loop do
            @lookout.sleep(@interval)
            break if @stopping

            look
          end
        end
      end

      # The daemon is going down: sleeping threads end at once; a pass under
      # way gets the grace to finish, then is let go and its adapter ended
      # (Call), so none runs on beside the next daemon's pass. What such a
      # pass had done is in the hook's state; the key embedded in each remote
      # item covers a forward cut short, so the next makes no second one.
      def stop
        threads = @mutex.synchronize do
          @stopping = true
          [*@threads.values, *@looking]
        end
        [@sleeper, @lookout].each(&:wake)
        join(threads, @grace)
        threads.each(&:kill)
        join(threads, Hooks::Call::KILL_GRACE + 1)
      end

      private

      # Waits for the threads to end, seconds at most for all of them.
      def join(threads, seconds)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
        threads.each { |t| t.join([deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC), 0].max) }
      end

      # Starts a thread for each hook that has none.
      def look
        hooks = configured
        return if hooks.nil? || hooks.empty?

        key = owner_key or return
        @mutex.synchronize do
          next if @stopping

          hooks.map(&:name).reject { |name| @threads[name]&.alive? }.each do |name|
            @threads[name] = Thread.new { watch(name, key) }
          end
        end
      end

      # The config's hooks as it is now; nil when it can't be read.
      def configured
        Config.load(@daemon.env).hooks.tap { trouble(:config, nil, over: "the config is read again") }
      rescue StandardError => e
        trouble(:config, "no pass until the config is fixed: #{reason(e)}")
        nil
      end

      # The owner key, to send the owner's questions by; nil without one.
      def owner_key
        @key ||= OwnerKey.load(OwnerKey.dir(@daemon.env))
        trouble(:key, ("no owner key; run wf owner init" unless @key))
        @key
      rescue StandardError => e
        trouble(:key, "not started: #{reason(e)}")
        nil
      end

      def reason(error) = Hooks.reason(error).delete_prefix("wf: ")

      # Logs what keeps every hook from its passes when that changes, and that
      # it's over (line nil).
      def trouble(what, line, over: nil)
        was = @mutex.synchronize { @troubles[what].tap { @troubles[what] = line } }
        say(line || over) if was != line && (line || over)
      end

      # A hook's passes, until the daemon stops or the hook is taken out of
      # the config.
      def watch(name, key)
        until @stopping
          hooks = configured
          hook = hooks&.find { |h| h.name == name }
          break if hooks && hook.nil?

          @sleeper.sleep(hook ? pass(hook, key) : @interval)
        end
        [@failures, @refused].each { |kept| kept.delete(name) }
      end

      # One pass; the seconds until the next. Any other error is taken as
      # Failed is, so it does not end the hook's thread.
      def pass(hook, key)
        pass = Hooks::Pass.new(hook, env: @daemon.env, clock: @daemon.clock, key: key).run
        say "#{hook.name} ok again" if @failures[hook.name].positive?
        @failures[hook.name] = 0
        refused(hook, pass.not_forwarded.sort)
        say "#{hook.name} #{pass.did}" unless pass.did.empty? # nothing for an idle pass
        @interval
      rescue StandardError => e
        delay = [@interval * (2**(@failures[hook.name] += 1)), @cap].min
        say "#{hook.name} failing: #{Hooks.reason(e)} (next try in #{delay}s)"
        delay
      end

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
