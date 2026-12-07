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
    # stopping the others; those whose workflow has no agent first, then,
    # once herdr's server answers, those that need it. herdr is waited for
    # at most HERDR_WAIT; still down then, the runs that need it are held. Nothing outside the registry is
    # recovered. A graceful stop (09) ends the wait and starts no further
    # resume; the resume op is called directly, past Server#answer's
    # refusal, so recovery checks for the stop itself.
    class Recovery
      # Seconds recovery waits for herdr's server before it holds the runs
      # that need it: long enough for a herdr service started at boot.
      HERDR_WAIT = 300

      attr_reader :herdr

      # herdr_up: ->(env) { true | false }, raising Adapter::Missing when
      # herdr is not installed, Adapter::Error when its answer can't be read; poll: seconds between its calls while herdr is down;
      # wait: seconds before giving up on it.
      def initialize(daemon, herdr_up:, poll:, out:, wait: HERDR_WAIT)
        @daemon = daemon
        @herdr_up = herdr_up
        @poll = poll
        @wait = wait
        @out = out
        @herdr = "unknown"
        @done = false
      end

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
        needs, free = candidates.partition { |e| needs_herdr?(e) }
        free.each do |e|
          break if halted?

          recover(e)
        end
        return if needs.empty? || halted?

        wait_for_herdr(@daemon.env.merge(needs.first["env"] || {}))
        needs.each do |e|
          break if halted?

          @herdr == "unreachable" ? hold(e) : recover(e)
        end
      rescue StandardError => e
        say "recovery stopped: #{e.message}"
      ensure
        @done = true
      end

      # Whether the run's workflow has an agent, so its resume binds herdr
      # (Runner#rebuild): read from the bound source, never evaluated. A log
      # or source that can't be read counts as needing it.
      def needs_herdr?(entry)
        st = @daemon.children.store(entry["root"])
        bound = st.events(entry["run"]).find { |e| e["type"] == "workflow.bound" } or return true
        Bundle.parse(st.blob(bound.dig("payload", "digest"))).calls?(:agent)
      rescue StandardError
        true
      end

      # D7: each poll until herdr's server answers, for at most @wait
      # seconds ("unreachable" then, and at once when herdr answers what wf
      # can't read; @unreachable says which, for hold); without herdr installed ("unknown"), recovery goes on
      # (such runs fail at bind, recorded).
      def wait_for_herdr(env)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @wait
        until @herdr_up.call(env)
          @herdr = "waiting"
          return if halted?
          if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
            @unreachable = "herdr did not answer within #{@wait.round} s; once it is up"
            return @herdr = "unreachable"
          end

          sleep @poll
        end
        @herdr = "up"
      rescue Adapter::Missing
        @herdr = "unknown"
      rescue Adapter::Error => e
        @unreachable = "herdr answered what wf can't read (#{e.message.lines.first.to_s.strip}); once it answers"
        @herdr = "unreachable"
      end

      # herdr is unreachable (no answer in time, or one wf can't read): the
      # run is not resumed, its entry kept for the next start (the machine's
      # trouble, not the run's), and why is recorded once, so the inbox
      # shows it.
      def hold(entry)
        run = entry["run"]
        why = "#{@unreachable}: wf resume #{run} --background"
        say "not recovered #{run}@#{entry["project"]}: #{why}"
        st = @daemon.children.store(entry["root"])
        last = st.events(run).last
        Recovery.not_resumed!(st, run, why) unless last && last["type"] == "run.not_resumed"
      rescue Store::Error => e
        say "not recovered #{run}@#{entry["project"]}: #{e.message}"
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
      # may be the stop's), and when herdr is the cause (the machine's
      # trouble, not the run's).
      def refused(entry, message)
        return if halted? || herdr_trouble?(entry, message)

        children = @daemon.children
        st = children.store(entry["root"])
        last = st.events(entry["run"]).last
        Recovery.not_resumed!(st, entry["run"], message) unless last && last["type"] == "run.not_resumed"
        children.release(entry["key"])
      end

      # Whether a refusal is herdr's: a run that needs herdr while herdr is
      # not up; with herdr not installed, only a refusal that names herdr,
      # so the run's own (its worktree gone) still drops the entry rather
      # than being retried on every start.
      def herdr_trouble?(entry, message)
        return false if @herdr == "up" || !needs_herdr?(entry)
        return true unless @herdr == "unknown"

        message.to_s.delete_prefix("wf: ").start_with?("herdr:")
      end

      def say(line) = @out.puts("wf: #{line}")
    end
  end
end
