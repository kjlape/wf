# frozen_string_literal: true

require "set"
require "time"

module Wf
  class Daemon
    # The runs the daemon holds and the children holding them (D1, D2): the
    # registry and the pid table, under one Mutex. #launch starts a child and
    # waits for its run.started; #reap (each server tick) settles the
    # children that exited.
    class Children
      # How long a launch waits for the child's run.started, and how often it
      # looks; how long a child that did not start in time gets after SIGTERM.
      WAIT = 30
      POLL = 0.1
      GRACE = Kill::GRACE

      attr_reader :registry

      def initialize(daemon, spawner: nil, wait: WAIT, grace: GRACE)
        @daemon = daemon
        @wait = wait
        @grace = grace
        @registry = Registry.new(daemon.paths.held_dir)
        @spawner = spawner || Spawner.new(env: daemon.env, wf_argv: daemon.wf_argv)
        @pids = {} # pid => registry key, for the children this daemon spawned
        @launching = Set.new # registry keys a launch is under way for
        @mutex = Mutex.new
      end

      def synchronize(&) = @mutex.synchronize(&)
      def child?(pid) = @mutex.synchronize { @pids.key?(pid) }
      # How many children this daemon spawned that have not been reaped.
      def count = @mutex.synchronize { @pids.size }
      def store(root) = Store.new(root, clock: @daemon.clock)

      # An id unused in root, written to the registry as an entry (pid nil)
      # before any child claims it; returns the entry.
      def reserve(root:, dir:, workflow:, env:)
        st = store(root)
        @mutex.synchronize do
          10.times do
            run = RunIds.new.next
            next if Dir.exist?(File.dirname(st.events_path(run))) || @registry.get(@registry.key(root, run))

            e = entry(run: run, root: root, dir: dir, workflow: workflow, env: env)
            @registry.put(e)
            return e
          end
          raise Error, "wf: could not pick an unused run id in #{root}"
        end
      end

      # A registry entry for run (D2).
      def entry(run:, root:, dir:, workflow:, env:)
        key = @registry.key(root, run)
        { "run" => run, "root" => root, "dir" => dir, "project" => project_name(root, dir, env),
          "workflow" => workflow, "env" => env, "since" => @daemon.clock.now.utc.iso8601, "pid" => nil,
          "log" => File.join(@daemon.paths.logs_dir, "#{key}.log") }
      end

      # Writes entry, spawns `<wf> <argv_tail>` for it with env (the request's
      # subset plus the op's own), and waits until the run's log has a new
      # run.started of that child's (by pid: another runner may take the run
      # first, and is not the daemon's). A child that exits first leaves the
      # registry as it was before (with keep_previous, the entry already
      # there; otherwise no entry) and is answered with the line of its own
      # output that says why (#refusal), "refused" true. A child with no
      # run.started in time is stopped (#stop) and the registry put back
      # the same way, so it can't start the run after the answer said it
      # did not. A run another launch
      # is under way for, or a child of this daemon holds, is refused before
      # anything is written or spawned: the check and the spawn share the
      # Mutex, so two resumes of one run never both spawn.
      def launch(entry, argv_tail, env:, keep_previous: false)
        st = store(entry["root"])
        run = entry["run"]
        key = @registry.key(entry["root"], run)
        before = started(st, run).size
        offset = File.size?(entry["log"]).to_i
        previous = pid = nil
        mine = false # whether this launch put key in @launching
        @mutex.synchronize do
          if (busy = busy(key, run))
            return busy
          end

          previous = @registry.get(key)&.except("key") if keep_previous
          @launching << key
          mine = true
          @registry.put(entry)
          pid = @spawner.spawn(argv_tail, dir: entry["dir"], env: env, root: entry["root"], log: entry["log"])
          @registry.update(key, pid: pid)
          @pids[pid] = key
        end
        wait_started(st, run, before, pid, entry["log"], offset) { @mutex.synchronize { restore(key, previous, pid) } }
      rescue SystemCallError => e
        raise unless pid.nil?

        raise Error, "wf: could not start #{@spawner.wf_argv.first}: #{e.message}"
      ensure
        # Whatever ended the launch, it is no longer under way, and an entry
        # it wrote for a child that never spawned is taken back.
        if mine
          @mutex.synchronize do
            restore(key, previous, nil) if pid.nil?
            @launching.delete(key)
          end
        end
      end

      # Deletes key's entry, unless a child of this daemon holds it by now.
      def release(key)
        @mutex.synchronize do
          e = @registry.get(key)
          @registry.delete(key) if e && !@pids.key?(e["pid"])
        end
      end

      # Each exited child is waited for and its entry settled; so is every
      # entry whose pid is not this daemon's child (an earlier daemon's).
      def reap
        @mutex.synchronize do
          @pids.keys.each do |pid|
            next unless exited?(pid)

            settle(@pids.delete(pid), own: pid)
          end
          @registry.all.each { |e| settle(e["key"], own: false) unless e["pid"].nil? || @pids.key?(e["pid"]) }
        end
      end

      private

      # Only the daemon's own children are waited for, by pid: a wait for any
      # child would take ones that other threads (Open3, git) wait for.
      def exited?(pid)
        !Process.wait2(pid, Process::WNOHANG).nil?
      rescue Errno::ECHILD
        true
      end

      # D2: an entry goes once its run is no longer running (ended, paused)
      # or some other process holds it; a running run nobody holds stays
      # (a crash: recovery reads it). An earlier daemon's child that still
      # holds its run is left to finish. own is the pid of the child of this
      # daemon that exited, or false; an entry some other child wrote since
      # is not that child's to settle.
      def settle(key, own:)
        e = @registry.get(key) or return
        return if own && e["pid"] != own

        st = store(e["root"])
        if st.live?(e["run"])
          @registry.delete(key) if own || lock_pid(st, e["run"]) != e["pid"]
        elsif !Signatures.project(st.events(e["run"])).running?
          @registry.delete(key)
        end
      rescue Store::Error
        nil # an unreadable log: keep the entry rather than guess
      end

      # The answer to a launch for key, while another is under way or a child
      # of this daemon holds it; nil when it may go ahead.
      def busy(key, run)
        return { "ok" => false, "error" => "wf: run #{run} is already being resumed by the daemon" } if @launching.include?(key)

        pid = @pids.key(key) or return nil
        { "ok" => false, "error" => "wf: run #{run} is already held by the daemon (pid #{pid})" }
      end

      # Puts back the entry from before a launch (previous, or none), unless
      # the entry there now is not the one this launch wrote (pid, nil
      # before its spawn).
      def restore(key, previous, pid)
        current = @registry.get(key)
        return if current && current["pid"] != pid

        previous ? @registry.put(previous) : @registry.delete(key)
      end

      def lock_pid(st, run) = File.read(st.run_lock_path(run)).to_i
      def started(st, run) = st.events(run).select { |e| e["type"] == "run.started" }

      # Whether a run.started after the first `before` is pid's.
      def started_by?(pid, st, run, before)
        started(st, run).drop(before).any? { |e| e.dig("payload", "pid") == pid }
      end

      def wait_started(st, run, before, pid, log, offset)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @wait
        loop do
          return { "ok" => true, "run" => run } if started_by?(pid, st, run, before)

          reap
          unless child?(pid)
            return { "ok" => true, "run" => run } if started_by?(pid, st, run, before)

            yield
            return { "ok" => false, "refused" => true,
                     "error" => refusal(log, offset) || "wf: the run's process exited before it started" }
          end
          if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
            stop(pid)
            yield
            return { "ok" => false, "error" => "wf: run #{run} did not start within #{@wait} s and was stopped; see #{log}" }
          end

          sleep POLL
        end
      end

      # Stops a child that did not start its run in time, so it can't start
      # it later: SIGTERM to its process group, SIGKILL to what is left of
      # the group after the grace, and the child waited for.
      def stop(pid)
        Kill.signal(Process.method(:kill), :TERM, -pid)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @grace
        until group_gone?(pid)
          break Kill.signal(Process.method(:kill), :KILL, -pid) if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

          sleep 0.05
        end
        @mutex.synchronize do
          @pids.delete(pid) and Process.wait(pid)
        rescue Errno::ECHILD
          nil
        end
      end

      # Whether pid's group has no process left; the child is waited for
      # once it exits, as a zombie would keep the group.
      def group_gone?(pid)
        @mutex.synchronize { @pids.key?(pid) && exited?(pid) && @pids.delete(pid) }
        Kill.gone?(Process.method(:kill), -pid)
      end

      # The child's last non-empty line, from what it wrote after offset (a
      # resume's log holds earlier children's output too), passing over
      # `usage:` lines: wf run prints its usage after the line that says
      # what was wrong (a missing input). What follows the line that the
      # workflow isn't trusted says what became of the run, and comes with it.
      def refusal(log, offset)
        File.open(log) do |f|
          f.seek(offset)
          lines = f.read.scrub.lines(chomp: true).reject { |l| l.strip.empty? || l.start_with?("usage: ") }
          untrusted = lines.rindex { |l| l.start_with?("wf: ") && l.include?(" is not trusted (sha256 ") }
          untrusted ? lines[untrusted..].join("\n") : lines.last
        end
      rescue SystemCallError
        nil
      end

      # The project's name as `wf run` there would name it.
      def project_name(root, dir, env)
        Project.resolve(cwd: dir, env: @spawner.child_env(env, root: root)).name
      rescue StandardError
        File.basename(dir)
      end
    end
  end
end
