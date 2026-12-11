# frozen_string_literal: true

require_relative "stop_flag"

module Wf
  class Daemon
    # Recovery (cycle daemon 08, D4, D7): at start, the daemon carries on the
    # runs it held that were live when it went down.
    #
    # #start, from Daemon#boot before the daemon serves: every registry entry
    # whose run ended or paused is dropped; one some process holds is left to
    # the reaper; a running run nobody holds is a candidate. Then, in a thread
    # (so status answers meanwhile): resume each candidate with
    # `wf resume <run> --recover` through the resume op, one failure not
    # stopping the others. First, at once, those whose workflow has no agent
    # and those whose multiplexer (Muxes.of_run) lacks :restore (tmux: it
    # brings nothing back after a reboot, so nothing is worth waiting for);
    # then, for each multiplexer with :restore (herdr), once it answers, the
    # runs that use it. Each is waited for at most MUX_WAIT; still down
    # then, the runs that use it are held. Nothing outside the registry is
    # recovered. A graceful stop (09) ends the wait and starts no further
    # resume; the resume op is called directly, past Server#answer's
    # refusal, so recovery checks for the stop itself.
    class Recovery
      # Seconds recovery waits for a multiplexer with :restore before it
      # holds the runs that use it: long enough for a herdr service started
      # at boot.
      MUX_WAIT = 300

      # mux_health: {kind => ->(env) { String }}, each multiplexer's health
      # (Adapter#health): "unreachable" is waited out, "not installed" (or
      # Adapter::Missing raised) goes on, any other answer is up;
      # Adapter::Error raised means an answer wf can't read. poll: seconds
      # between its calls while it is down; wait: seconds before giving up
      # on it.
      def initialize(daemon, mux_health:, poll:, out:, wait: MUX_WAIT)
        @daemon = daemon
        @mux_health = mux_health
        @poll = poll
        @wait = wait
        @out = out
        @states = Hash.new("unknown")
        @unreachable = {}
        @restores = {}
        @done = false
      end

      # Recovery's state of kind: "unknown" (not waited for, or not
      # installed), "waiting", "up" or "unreachable".
      def state(kind) = @states[kind]
      def herdr = state(:herdr)

      def done? = @done

      # `wf resume <run> --recover` was refused before it took the run: the
      # refusal's first line is recorded as run.not_resumed, holding the run's
      # lock just for it, so the inbox shows why the run stays stale. Nothing
      # is recorded for a run that is missing, live, ended or paused.
      def self.not_resumed!(store, run, message)
        return unless run && File.exist?(store.events_path(run))

        store.hold_run(run) do
          next unless Signatures.project(store.events(run)).running?

          reason = message.to_s.lines.first.to_s.chomp.delete_prefix("wf: ")
          store.append(run, type: "run.not_resumed", author: "runner",
                            payload: { "by" => "daemon", "cause" => "recover", "reason" => reason })
        end
      rescue Store::Error
        nil # someone else holds it: not ours to record
      end

      def start
        candidates = sweep
        @thread = Thread.new { recover_all(candidates) }
      end

      # The daemon is going down: recovery stops where it is, as the daemon's
      # children are left where they are.
      def stop
        @thread&.kill
        @thread&.join(5)
      end

      # The registry's running runs nobody holds; ended and paused ones are
      # dropped. An entry whose log can't be read is kept and not recovered.
      def sweep
        children = @daemon.children
        children.registry.all.select do |e|
          st = children.store(e["root"])
          next false if st.live?(e["run"])
          next true if Signatures.project(st.events(e["run"])).running?

          children.synchronize { children.registry.delete(e["key"]) }
          false
        rescue Store::Error
          false
        end
      end

      private

      def recover_all(candidates)
        waiting = candidates.group_by { |e| waits_on(e) }
        (waiting.delete(nil) || []).each do |e|
          break if halted?

          recover(e)
        end
        waiting.each do |kind, entries|
          return if halted?

          wait_for(kind, @daemon.env.merge(entries.first["env"] || {}))
          entries.each do |e|
            break if halted?

            @states[kind] == "unreachable" ? hold(e, kind) : recover(e)
          end
        end
      rescue StandardError => e
        say "recovery stopped: #{e.message}"
      ensure
        @done = true
      end

      # The multiplexer the run's resume would wait for: its own
      # (#mux_for) when that has :restore, else nil.
      def waits_on(entry)
        kind = mux_for(entry)
        kind if kind && restores?(kind)
      end

      # The kind of multiplexer the run's resume binds (Runner#rebuild), read
      # from its log and bound source, never evaluated: nil when its workflow
      # has no agent. A log or source that can't be read counts as herdr's,
      # as Muxes.of_run's default.
      def mux_for(entry)
        st = @daemon.children.store(entry["root"])
        bound = st.events(entry["run"]).find { |e| e["type"] == "workflow.bound" } or return Muxes::HERDR[:kind]
        return unless Bundle.parse(st.blob(bound.dig("payload", "digest"))).calls?(:agent)

        Muxes.of_run(st, entry["run"])[:kind]
      rescue StandardError
        Muxes::HERDR[:kind]
      end

      # Whether kind's multiplexer brings its agents back after a reboot
      # (:restore); a kind with no adapter built does not.
      def restores?(kind)
        @restores.fetch(kind) do
          @restores[kind] = !Muxes::KINDS[kind].nil? &&
                            Muxes.build(kind, env: @daemon.env, invocation_dir: Dir.pwd).capabilities.include?(:restore)
        end
      end

      # D7: each poll until kind's multiplexer answers, for at most @wait
      # seconds ("unreachable" then, and at once when it answers what wf
      # can't read; @unreachable[kind] says which, for hold); not installed
      # ("unknown"), recovery goes on (such runs fail at bind, recorded).
      def wait_for(kind, env)
        health = @mux_health.fetch(kind)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @wait
        loop do
          said = health.call(env)
          return @states[kind] = "unknown" if said == "not installed"
          return @states[kind] = "up" unless said == "unreachable"

          @states[kind] = "waiting"
          return if halted?
          if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
            @unreachable[kind] = "#{kind} did not answer within #{@wait.round} s; once it is up"
            return @states[kind] = "unreachable"
          end

          sleep @poll
        end
      rescue Adapter::Missing
        @states[kind] = "unknown"
      rescue Adapter::Error => e
        @unreachable[kind] = "#{kind} answered what wf can't read (#{e.message.lines.first.to_s.strip}); once it answers"
        @states[kind] = "unreachable"
      end

      # kind's multiplexer is unreachable (no answer in time, or one wf
      # can't read): the run is not resumed, its entry kept for the next
      # start (the machine's trouble, not the run's), and why is recorded
      # once, so the inbox shows it.
      def hold(entry, kind)
        run = entry["run"]
        why = "#{@unreachable[kind]}: wf resume #{run} --background"
        say "not recovered #{run}@#{entry["project"]}: #{why}"
        st = @daemon.children.store(entry["root"])
        last = st.events(run).last
        record(st, run, why) unless last && last["type"] == "run.not_resumed"
      rescue Store::Error => e
        say "not recovered #{run}@#{entry["project"]}: #{e.message}"
      end

      # not_resumed!, kept apart from Children#reap: the lock it takes for a
      # moment would look to reap like another runner's, which drops the
      # run's entry.
      def record(store, run, message)
        @daemon.children.synchronize { Recovery.not_resumed!(store, run, message) }
      end

      # The daemon is going down, or a graceful stop is asked for (the stop
      # op, or the stop request a child would refuse to start under, D5):
      # no further resume starts. The candidates left keep their entries,
      # so the next start recovers them.
      def halted?
        @daemon.stopping? || !@daemon.stop_request.nil? || !StopFlag.new(@daemon.env).request.nil?
      end

      def recover(entry)
        run = entry["run"]
        name = "#{run}@#{entry["project"]}"
        say "recovering #{name}"
        answer = Server::OPS["resume"].call(@daemon, { "root" => entry["root"], "dir" => entry["dir"], "run" => run,
                                                       "env" => entry["env"] || {}, "recover" => true })
        unless answer["ok"]
          say "not recovered #{name}: #{answer["error"]}"
          return refused(entry, answer["error"]) if answer["refused"]

          return
        end

        rec = @daemon.children.store(entry["root"]).events(run).reverse.find { |e| e["type"] == "run.recovered" }
        what = rec && rec["payload"].values_at("kind", "step").compact.join(" ")
        say "recovered #{name}#{" (#{what})" unless what.to_s.empty?}"
      rescue Daemon::Error => e
        # The child could not be spawned (its directory is gone): no wf
        # resume ran to record why, so refused records it.
        say "not recovered #{name}: #{e.message.delete_prefix("wf: ")}"
        refused(entry, e.message)
      rescue StandardError => e
        say "not recovered #{name}: #{e.message}"
      end

      # The run's resume was refused: the refusal is recorded once (the
      # child's `wf resume --recover` records its own; the daemon records one
      # when none is there) and the entry is dropped, so no later start tries
      # again; the run stays stale for the owner to resume or clean. Kept
      # instead, for the next start: while a stop is asked for (the refusal
      # may be the stop's), and when a multiplexer recovery waits on is the
      # cause (the machine's trouble, not the run's).
      def refused(entry, message)
        return if halted? || mux_trouble?(entry, message)

        children = @daemon.children
        st = children.store(entry["root"])
        last = st.events(entry["run"]).last
        record(st, entry["run"], message) unless last && last["type"] == "run.not_resumed"
        children.release(entry["key"])
      end

      # Whether a refusal is the multiplexer's: a run whose multiplexer
      # recovery waits on (#waits_on) while it is not up; with it not
      # installed, only a refusal that names it ("herdr: ..."), so the run's
      # own (its worktree gone) still drops the entry rather than being
      # retried on every start. A run on a multiplexer without :restore
      # (tmux) is never held for it.
      def mux_trouble?(entry, message)
        kind = waits_on(entry) or return false
        return false if @states[kind] == "up"
        return true unless @states[kind] == "unknown"

        message.to_s.delete_prefix("wf: ").start_with?("#{kind}:")
      end

      def say(line) = @out.puts("wf: #{line}")
    end
  end
end
