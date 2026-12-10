# frozen_string_literal: true

require "socket"
require_relative "resume"
require_relative "signatures"

module Wf
  # `wf detach <run>` (cycle detach): which runs may move from a terminal's
  # runner into the daemon. Every refusal writes nothing and signals no
  # process: the run carries on where it is.
  module Detach
    class Refused < StandardError; end

    # Until the handover (cycle detach 02) is built.
    NOT_BUILT = "wf: detaching a live run is not built yet"

    # The lock file's third field: the runner traps SIGUSR1 (overview Q1).
    ADVERTISED = Store::DETACH_FIELD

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

    # Raises Refused with the line for the first reason the run can't move:
    # the run's own state first, then the daemon's (overview Q6). shown: the
    # id as the owner typed it.
    def check!(store:, run:, shown:, env:, proc_dir: "/proc")
      events = store.events(run)
      state = Signatures.project(events)
      started = events.reverse.find { |e| e["type"] == "run.started" }&.fetch("payload", {}) || {}
      check_run!(store, run, shown, state, started, env, proc_dir)
      check_daemon!(env, shown)
    end

    def check_run!(store, run, shown, state, started, env, proc_dir)
      raise Refused, "wf: #{shown} has ended" unless [nil, :running, :paused].include?(state.state)
      if state.state != :paused && !store.live?(run)
        raise Refused, "wf: #{shown} is stale (no runner holds it); wf resume #{shown} --background"
      end
      raise Refused, "wf: #{shown} is paused; wf resume #{shown} --background" if state.state == :paused
      raise Refused, "wf: #{shown} is already in the daemon" if in_daemon?(env, store, run)

      host = started["host"]
      raise Refused, "wf: #{shown} is held by a runner on #{host}; detach it there" if host && host != Socket.gethostname

      pid, advertised = lock_holder(store, run)
      raise Refused, "wf: #{shown} is held by another user's runner" if pid && other_user?(pid, proc_dir)
      return if advertised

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

    # The daemon's registry names the run (read from its files, so a daemon
    # that is down still knows its children's runs).
    def in_daemon?(env, store, run)
      Daemon::Registry.new(Daemon::Paths.new(env).held_dir).all.any? do |e|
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
