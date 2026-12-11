# frozen_string_literal: true

require "fileutils"
require "set"
require_relative "../clock"
require_relative "../stores"
require_relative "../signatures"
require_relative "../views/daemon"

module Wf
  class Daemon
    # A graceful stop (pitch section 4; overview D5, D6, D12), in two halves
    # so the TUI can start one without waiting: Stopping.begin writes the
    # stop request and tells the daemon; #wait watches every live run on the
    # machine until each has paused or ended, kills what is left when the
    # timeout runs out, and waits for the daemon to exit.
    class Stopping
      NEXT = "wf daemon start, then wf daemon resume --all"
      POLL = 1
      # How long the daemon is waited for once a run it may hold could not be
      # killed: its loop reaps what did stop within a tick or two, but it
      # never exits while it holds that run. Also how long a killed run's
      # lock is waited for to free.
      UNSTOPPED_GRACE = 5

      # The stop request ({id:, why:, at:, by:, boot_id:}).
      attr_reader :request
      # The daemon's answer to the stop op, nil when no daemon was running.
      attr_reader :daemon

      # Writes the stop request and, when the daemon is running, sends it the
      # stop op. What the daemon holds is read first, while it still answers,
      # and so are the live runs: a run may see the request and pause before
      # #wait looks, and it is still one this stop paused.
      # The stopping lock is taken before the request is written and held
      # until #wait ends (or #release), so a start never clears the request
      # of a stop under way, even one that has yet to tell the daemon.
      def self.begin(env, why:, clock: Clock.new)
        lock = hold_stopping_lock(env)
        status = daemon_status(env)
        runs = Stores.machine(env: env, clock: clock).live_runs
        request = StopFlag.new(env, clock: clock).write!(why: why)
        answer = begin
          status && Client.request(env, { "op" => "stop", "id" => request[:id], "why" => why }, timeout: 5)
        rescue Client::Down
          nil
        end
        held = (status || {}).fetch("held", []).map { |h| [h["root"], h["run"]] }
        new(env, request: request, daemon: answer, held: held, runs: runs, clock: clock)
          .tap { |s| s.stopping_lock = lock }
      rescue StandardError
        lock&.close
        raise
      end

      # Shared, so a second stop may wait too; a start (Commands::Start)
      # refuses while anyone holds it. Released when #wait ends, on
      # #release, or when the process dies.
      def self.hold_stopping_lock(env)
        paths = Paths.new(env)
        FileUtils.mkdir_p(paths.dir, mode: 0o700)
        File.open(paths.stopping, File::RDWR | File::CREAT, 0o600).tap { |f| f.flock(File::LOCK_SH) }
      end

      # Whether a stop is under way (it holds the stopping lock from before
      # its request is written until its wait ends), with or without a daemon.
      def self.waiting?(env)
        File.open(Paths.new(env).stopping, File::RDONLY) do |f|
          got = f.flock(File::LOCK_EX | File::LOCK_NB)
          f.flock(File::LOCK_UN) if got
          !got
        end
      rescue Errno::ENOENT
        false
      end

      def self.daemon_status(env)
        return nil unless Daemon.lock_held?(Paths.new(env).lock)

        answer = Client.request(env, { "op" => "status" }, timeout: 2)
        answer if answer["ok"]
      rescue Client::Down
        nil
      end

      # held: [root, run] of each run the daemon holds (status's held), so a
      # run killed mid-step is said to be recovered rather than stale.
      # runs: the runs live before the request was written (Stopping.begin);
      # #wait adds those live when it starts.
      # kill: how a run is killed (Kill.run).
      def initialize(env, request:, daemon:, held: [], runs: [], clock: Clock.new, kill: Kill.method(:run))
        @env = env
        @request = request
        @daemon = daemon
        @held = held.to_set
        @runs = runs
        @clock = clock
        @kill = kill
      end

      # Prints the runs and their changes on out until none is live and the
      # daemon has exited; timeout (seconds, nil for none, 0 for --now) then
      # kills the runs still live. 0 when every run paused or ended, 1 when
      # it had to kill or was interrupted (ctrl-c leaves the request).
      def wait(timeout:, out:)
        @out = out
        @stopping_lock ||= self.class.hold_stopping_lock(@env)
        @stores = Stores.machine(env: @env, clock: @clock)
        @said = {}
        @killed = []
        @unstopped = []
        runs = (@runs | @stores.live_runs).sort
        out.puts "wf: pausing #{count(runs.size, "run")}; no new steps will start"
        runs.each { |run| introduce(run) }
        watch(runs, timeout)
        await_daemon
        out.puts summary(runs)
        @finished = true
        @killed.empty? && (@daemon.nil? || @daemon["ok"]) ? 0 : 1
      rescue Interrupt
        out.puts "wf: left the rest to finish; they pause as their steps end"
        1
      ensure
        release
      end

      # Lets go of the stopping lock: for a stop begun but not waited on
      # (the TUI's S), once the daemon has the request.
      def release
        @stopping_lock&.close
        @stopping_lock = nil
      end

      attr_writer :stopping_lock # :nodoc: set by Stopping.begin

      # Whether a start may follow (11): #wait ran to its end (no ctrl-c),
      # the daemon took the stop or none was running, and it is down. Kills
      # do not forbid it: the runs the daemon held are recovered by the start.
      def startable? = @finished == true && (@daemon.nil? || @daemon["ok"]) && !@up

      private

      def watch(runs, timeout)
        started = @clock.now
        waiting = nil
        loop do
          (@stores.live_runs - runs).each do |run|
            runs << run
            introduce(run)
          end
          # Each run's lock is read before its log: a runner appends its
          # last event before it lets go of the lock, so a run seen not live
          # here has its outcome in the log read next.
          live = runs.select { |run| @stores.live?(run) } - @killed
          runs.each { |run| report(run, live.include?(run)) }
          break if live.empty?

          if timeout && @clock.now - started >= timeout
            live.each { |run| kill(run) }
            next
          end
          if live.size != waiting
            waiting = live.size
            @out.puts "wf: waiting on #{count(waiting, "step")}; ctrl-c leaves the rest to finish, " \
                      "wf daemon stop --now stops them"
          end
          @clock.sleep(POLL)
        end
      end

      def introduce(run)
        events = @stores.events(run)
        @said[run] = nil
        @out.puts "  #{Views::Daemon.run_line(run, Signatures.project(events), events, now: @clock.now, held: held?(run))}"
      rescue Store::Error
        nil
      end

      # Prints the run's line again when it has paused, ended or gone stale.
      # live: whether its lock was held, read before its log.
      def report(run, live)
        return if @killed.include?(run)

        s = Signatures.project(@stores.events(run))
        said = outcome(s, live)
        return if said == @said[run]

        @said[run] = said
        @out.puts "  #{[run, s.workflow, said].join(Views::Daemon::SEP)}"
      rescue Store::Error
        nil
      end

      def outcome(s, live)
        case s.state
        when :paused then s.paused[:waiting] ? "paused (waiting on the owner)" : "paused (after #{s.step})"
        when :running then live ? nil : "stale: its runner exited without pausing"
        else "ended #{s.state}"
        end
      end

      # Kills a run still live (D6), waits up to UNSTOPPED_GRACE for its lock
      # to free, and says so. A lock still held then is held by something
      # other than the runner killed (a child that inherited its fd), so the
      # run is not stopped. A run with no runner to signal that is no longer
      # live paused or ended on its own just before the kill: it is said so.
      def kill(run)
        events = @stores.events(run)
        s = Signatures.project(events)
        store, local = @stores.route(run)
        killed = @kill.call(store, local)
        return report(run, false) if !killed && !store.live?(local)

        @killed << run
        said = if !killed
                 @unstopped << run
                 "not stopped: its lock names no runner wf can signal"
               elsif !lock_freed?(store, local)
                 @unstopped << run
                 "not stopped: its runner was killed, but something still holds its lock"
               else
                 cut(run, Views::Daemon.doing(s, events, @clock.now))
               end
        @out.puts "  #{[run, s.workflow, said].join(Views::Daemon::SEP)}"
      end

      def lock_freed?(store, local)
        deadline = @clock.now + UNSTOPPED_GRACE
        while store.live?(local)
          return false if @clock.now >= deadline

          @clock.sleep(0.05)
        end
        true
      end

      def cut(run, doing)
        if held?(run)
          "stopped mid-step#{" (#{doing})" if doing}; recovered at the next start"
        else
          "stopped mid-step; it is stale: wf resume --background #{run}"
        end
      end

      # Until the daemon's lock frees, when it took the stop; for no more
      # than UNSTOPPED_GRACE when a run was not stopped, since the daemon
      # waits on that run's runner. @up: whether it is still running then.
      def await_daemon
        return unless @daemon && @daemon["ok"]

        deadline = @clock.now + UNSTOPPED_GRACE unless @unstopped.empty?
        while (@up = Daemon.lock_held?(Paths.new(@env).lock))
          break if deadline && @clock.now >= deadline

          @clock.sleep(POLL)
        end
      end

      def summary(runs)
        paused = runs.count do |run|
          p = Signatures.project(@stores.events(run)).paused
          p && p[:stop] == @request[:id]
        rescue Store::Error
          false
        end
        stopped = @killed.size - @unstopped.size
        done = count(paused, "run") + " paused"
        done += ", #{stopped} stopped mid-step" if stopped.positive?
        done += ", #{@unstopped.size} not stopped" unless @unstopped.empty?
        return "wf: #{done}; #{still_up}" if @up

        "wf: #{done}; #{daemon_said}. #{NEXT}"
      end

      # The daemon did not exit: it still holds a run that was not stopped.
      def still_up
        holding = @unstopped.select { |run| held?(run) }
        return "the daemon is still up: wf daemon status says what it holds" if holding.empty?

        runners = holding.size == 1 ? "its runner has" : "their runners have"
        "the daemon is still up, holding #{holding.join(", ")}: once #{runners} exited, the daemon stops"
      end

      def daemon_said
        return "the daemon was not running" unless @daemon
        return "the daemon did not stop (#{@daemon["error"]})" unless @daemon["ok"]

        "the daemon stopped"
      end

      def held?(run)
        store, local = @stores.route(run)
        @held.include?([store.root, local])
      end

      def count(n, noun) = "#{n} #{noun}#{"s" unless n == 1}"
    end
  end
end
