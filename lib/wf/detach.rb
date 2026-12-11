# frozen_string_literal: true

require "socket"
require_relative "resume"
require_relative "signatures"
require_relative "views/daemon"

module Wf
  # `wf detach <run>` (cycle detach): which runs may move from a terminal's
  # runner into the daemon. Every refusal writes nothing and signals no
  # process: the run carries on where it is.
  module Detach
    class Refused < StandardError; end
    # Ctrl-C while #move waits, the runner asked already.
    class StoppedWaiting < StandardError; end

    # The lock file's third field: the runner traps SIGUSR1 (overview Q1).
    ADVERTISED = Store::DETACH_FIELD

    # How long wf detach waits for the daemon to take the run (overview Q6;
    # the resume op itself waits up to Children::WAIT), and how often it
    # reads the run's log.
    WAIT = 30
    POLL = 0.1

    module_function

    # [store, run] for a run id as wf resume takes it: a plain id is this
    # project's, <run>@<project> goes through Resume.target. Raises Refused
    # (or Resume::Refused, Store::Error) when there is no such run.
    # store and stores: callables giving this project's Store and Stores.
    def locate(store:, stores:, qrun:)
      if qrun.include?(Stores::SEP)
        t = Resume.target(stores.call, qrun)
        return [t.store, t.run]
      end

      store = store.call
      raise Refused, "wf: no run #{qrun} in #{store.root}" unless File.exist?(store.events_path(qrun))

      [store, qrun]
    end

    # The pid of the run's runner, which may be asked to detach it. Raises
    # Refused with the line for the first reason the run can't move: the
    # run's own state first, then the daemon's (overview Q6). shown: the id
    # as the owner typed it.
    def check!(store:, run:, shown:, env:, proc_dir: "/proc")
      events = store.events(run)
      state = Signatures.project(events)
      started = events.reverse.find { |e| e["type"] == "run.started" }&.fetch("payload", {}) || {}
      pid = check_run!(store, run, shown, state, started, env, proc_dir, events)
      check_daemon!(env, shown)
      pid
    rescue Errno::EACCES # the run's files
      raise Refused, theirs_line(shown)
    end

    def check_run!(store, run, shown, state, started, env, proc_dir, events)
      raise Refused, "wf: #{shown} has ended" unless [nil, :running, :paused].include?(state.state)
      if state.state != :paused && !store.live?(run)
        raise Refused, not_started_line(shown) if handing_over?(store, run, env, events)

        raise Refused, "wf: #{shown} is stale (no runner holds it); wf resume #{shown} --background"
      end
      raise Refused, "wf: #{shown} is paused; wf resume #{shown} --background" if state.state == :paused
      pid, advertised = lock_holder(store, run)
      raise Refused, "wf: #{shown} is already in the daemon" if in_daemon?(env, store, run, started, pid, advertised)

      host = started["host"]
      raise Refused, "wf: #{shown} is held by a runner on #{host}; detach it there" if host && host != Socket.gethostname

      raise Refused, theirs_line(shown) if pid && other_user?(pid, proc_dir)
      return pid if pid && advertised

      version = started["runner_version"]
      from = version ? "wf #{version}, before detach" : "a wf before detach"
      raise Refused, "wf: #{shown}'s runner is from #{from}; it can't be detached"
    end

    def check_daemon!(env, shown)
      status = daemon_status(env)
      unless status
        raise Refused, "wf: the daemon is not running; wf daemon start (or wf daemon install), then wf detach #{shown}"
      end
      raise Refused, "wf: the daemon is stopping; try again once it's running" if status["stopping"]
    end

    # Asks the run's runner to detach it (SIGUSR1 to pid, the one check!
    # answered) and waits until the daemon's child has started it
    # after the runner's run.detached. Returns the lines to print; raises
    # Refused when the run ended or paused first, the runner went away
    # without handing it over, or nothing came within wait seconds (the
    # runner still moves at its next safe point, or has let go of it and the
    # daemon is yet to start it). In a script step it does
    # not wait (Q6, slice 04): the runner moves once the script ends, and
    # asking again only sets the flag that is already set. Ctrl-C once the
    # runner is asked raises StoppedWaiting: it can't be asked not to.
    def move(store:, run:, shown:, env:, pid:, wait: WAIT, kill: Process.method(:kill))
      sent = false
      events = store.events(run)
      # A run.detached already there, with nobody started since, is another
      # wf detach's: this one waits for the same move.
      seen = handed_off(events)&.then { |e| e["seq"] - 1 } || events.last&.fetch("seq") || 0
      script = Views::Daemon.open_script(events)
      # Another process may hold it by now (the daemon's child, say).
      pid = check!(store: store, run: run, shown: shown, env: env) unless held_by?(store, run, pid)
      begin
        holding_interrupts do
          kill.call("USR1", pid)
          sent = true
        end
      rescue Errno::ESRCH
        check!(store: store, run: run, shown: shown, env: env) # it ended or crashed just now: say which
        raise Refused, gone_line(shown)
      end
      return [script_line(shown, script)] if script

      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + wait
      loop do
        events = store.events(run)
        lines = moved(events, seen, pid, store, run, env)
        return lines if lines

        # A run the runner kept and then ended (Ctrl-C) or paused says that.
        left!(events, seen, shown, pid, store, run, env)
        kept!(events, seen, shown, pid)
        if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
          raise Refused, not_started_line(shown) if handed_off(events)

          raise Refused, "wf: #{shown}'s runner did not hand it to the daemon within #{wait} s; " \
                         "it moves at its next safe point"
        end

        sleep POLL
      end
    rescue Interrupt
      raise unless sent

      raise StoppedWaiting, "wf: stopped waiting; #{shown} still moves to the daemon when it can"
    rescue Errno::EPERM, Errno::EACCES # the signal, or the run's files
      raise Refused, theirs_line(shown)
    end

    # Ctrl-C during the block raises once it is done, so none comes between
    # the signal to the runner and the note that it was sent. Only the main
    # thread is interrupted; another (wf tui's) leaves the handler alone.
    def holding_interrupts
      return yield unless Thread.current == Thread.main

      pressed = false
      previous = Signal.trap("INT") { pressed = true }
      begin
        yield
      ensure
        Signal.trap("INT", previous || "DEFAULT")
        Process.kill("INT", Process.pid) if pressed
      end
    end

    def held_by?(store, run, pid) = store.live?(run) && lock_holder(store, run).first == pid

    # The run.detached no runner has started the run after, or nil: its
    # terminal's runner has let it go, or is about to.
    def handed_off(events)
      last = events.reverse_each.find { |e| %w[run.detached run.started run.ended].include?(e["type"]) }
      last if last && last["type"] == "run.detached"
    end

    # Whether a run nobody holds is on its way to the daemon: handed off
    # (events, or the log since), by a runner that still waits on the daemon
    # or with the daemon's launch of it under way.
    def handing_over?(store, run, env, events)
      return false unless handed_off(events) || handed_off(store.events(run))

      pid, = lock_holder(store, run)
      (pid && alive?(pid)) || !daemon_entry(env, store, run).nil?
    end

    # Owner-approved wording (review round).
    def not_started_line(shown)
      "wf: #{shown} left its terminal, but the daemon has not started it yet; check wf show #{shown}"
    end

    def theirs_line(shown) = "wf: #{shown} is held by another user's runner"
    def gone_line(shown) = "wf: #{shown}'s runner could not hand it to the daemon; wf resume #{shown} --background"

    # What is said of a run asked to detach while a script runs (slice 04;
    # the key's too, slice 08).
    def script_line(shown, script)
      p = script["payload"]
      "wf: #{shown} is running a script (#{p["step"]}: #{p["command"]}); it moves to the daemon when the script ends"
    end

    # The pitch's two lines, once a run.started{cause: resume} from another
    # process, a daemon child's, follows a run.detached written after seen.
    # When another runner (not the daemon) took the run in the handover's
    # window and holds it: the runner's own line (slice 06); one that has let
    # go of it again is left! to say. run.started's holder says which it was.
    # From a wf before holder, the daemon's registry does: it names that
    # process for the run (or, with no entry, it no longer holds the run: the
    # daemon's child has finished it). The op writes its entry before it
    # spawns, so a daemon child holding the run always has one. Else nil: a
    # launch may still be writing its entry.
    def moved(events, seen, pid, store, run, env)
      fresh = events.select { |e| e["seq"] > seen }
      at = fresh.index { |e| e["type"] == "run.detached" } or return
      started = fresh[(at + 1)..].find do |e|
        e["type"] == "run.started" && e.dig("payload", "cause") == "resume" && e.dig("payload", "pid") != pid
      end
      return unless started

      by = started.dig("payload", "pid")
      holder = started.dig("payload", "holder")
      entry = daemon_entry(env, store, run)
      other = holder ? holder != "daemon" : entry.nil?
      if other && store.live?(run) && lock_holder(store, run).first == by
        return ["wf: #{run} is now held by another runner"]
      end
      return if holder == "terminal" || (holder.nil? && entry && entry["pid"] != by)

      workflow = events.find { |e| e["type"] == "workflow.bound" }&.dig("payload", "workflow")
      step = fresh[at].dig("payload", "step")
      project = project_name(env, store, run)
      ["wf: #{run} is now in the daemon (#{[project, workflow, ("at #{step}" if step)].compact.join(", ")})",
       "wf: follow it with: wf show #{run}#{Stores::SEP}#{project}, or wf tui"]
    end

    # Raises Refused with the runner's line when it took the run back after
    # its run.detached (slice 06): a run.started{cause: resume} from the same
    # pid, with the daemon's error.
    def kept!(events, seen, shown, pid)
      fresh = events.select { |e| e["seq"] > seen }
      at = fresh.index { |e| e["type"] == "run.detached" } or return
      kept = fresh[(at + 1)..].find do |e|
        e["type"] == "run.started" && e.dig("payload", "cause") == "resume" && e.dig("payload", "pid") == pid
      end
      return unless kept

      raise Refused, "wf: the daemon could not take #{shown} (#{kept.dig("payload", "daemon_refused")}); " \
                     "#{shown} stays in this terminal"
    end

    # Raises Refused when the run will not move: it ended or paused (a stop
    # wins over a detach), or its runner let go of it without the daemon
    # taking it.
    def left!(events, seen, shown, pid, store, run, env)
      state = Signatures.project(events)
      raise Refused, "wf: #{shown} has ended" unless [nil, :running, :paused].include?(state.state)
      raise Refused, "wf: #{shown} is paused; wf resume #{shown} --background" if state.state == :paused
      return if store.live?(run) || alive?(pid)
      # The daemon's child may have started it since the log was read.
      return if moved(store.events(run), seen, pid, store, run, env)

      raise Refused, gone_line(shown)
    end

    def alive?(pid)
      Process.kill(0, pid)
      true
    rescue Errno::ESRCH
      false
    rescue Errno::EPERM
      true
    end

    # The project the daemon's registry names for the run, else the root's
    # noted name.
    def project_name(env, store, run)
      daemon_entry(env, store, run)&.fetch("project", nil) || Projects.new(env).all.find { |p| File.expand_path(p.root) == store.root }&.name ||
        File.basename(File.dirname(store.root))
    end

    # Whether pid, the run's lock holder, is the daemon's child: its registry
    # entry names it (read from its files, so a daemon that is down still
    # knows its children's runs), or has no pid yet (a launch under way),
    # when the holder is no terminal's (it would advertise); or the log's
    # latest run.started says so. An entry a crashed daemon left says
    # nothing of a terminal that has taken the run since.
    def in_daemon?(env, store, run, started, pid, advertised)
      return true if started["holder"] == "daemon" && started["pid"] == pid && [nil, Socket.gethostname].include?(started["host"])

      entry = daemon_entry(env, store, run) or return false
      entry["pid"].nil? ? !advertised : entry["pid"] == pid
    end

    # The daemon's registry entry for the run, or nil.
    def daemon_entry(env, store, run)
      Daemon::Registry.new(Daemon::Paths.new(env).held_dir).all.find do |e|
        e["run"] == run && File.expand_path(e["root"].to_s) == store.root
      end
    end

    # [pid, advertises detach?] from the run's lock file (`<pid> <run>
    # [detach]`), or [nil, false] when it can't be read.
    def lock_holder(store, run)
      pid, _, field = File.read(store.run_lock_path(run)).split
      [pid.to_i.positive? ? pid.to_i : nil, field == ADVERTISED]
    rescue SystemCallError
      [nil, false]
    end

    # /proc/<pid> is not this user's. A process that is gone, or no /proc,
    # is not refused here: the kernel refuses another user's signal anyway.
    def other_user?(pid, proc_dir)
      File.stat(File.join(proc_dir, pid.to_s)).uid != Process.uid
    rescue SystemCallError
      false
    end

    # The status op's answer, or nil when no daemon is running.
    def daemon_status(env)
      return nil unless Daemon.lock_held?(Daemon::Paths.new(env).lock)

      answer = Daemon::Client.request(env, { "op" => "status" }, timeout: 2)
      answer if answer["ok"]
    rescue Daemon::Client::Down
      nil
    end
  end
end
