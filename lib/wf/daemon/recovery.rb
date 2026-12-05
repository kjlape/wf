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
    # (so status answers meanwhile): wait for herdr's server, and resume each
    # candidate with `wf resume <run> --recover` through the resume op, one
    # failure not stopping the others. Nothing outside the registry is
    # recovered. A graceful stop (09) ends the wait and starts no further
    # resume; the resume op is called directly, past Server#answer's
    # refusal, so recovery checks for the stop itself.
    class Recovery
      attr_reader :herdr

      # herdr_up: ->(env) { true | false }, raising Adapter::Error when herdr
      # is not there; poll: seconds between its calls while herdr is down.
      def initialize(daemon, herdr_up:, poll:, out:)
        @daemon = daemon
        @herdr_up = herdr_up
        @poll = poll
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
        return if candidates.empty?

        wait_for_herdr(@daemon.env.merge(candidates.first["env"] || {}))
        candidates.each do |e|
          break if halted?

          recover(e)
        end
      rescue StandardError => e
        say "recovery stopped: #{e.message}"
      ensure
        @done = true
      end

      # D7: each poll until herdr's server answers, with no limit; without
      # herdr, recovery goes on (such runs fail at bind, recorded).
      def wait_for_herdr(env)
        until @herdr_up.call(env)
          @herdr = "waiting"
          return if halted?

          sleep @poll
        end
        @herdr = "up"
      rescue Adapter::Error
        @herdr = "unknown"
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
      # may be the stop's), and while herdr is not reachable (the machine's
      # trouble, not the run's).
      def refused(entry, message)
        return if halted? || @herdr == "unknown"

        children = @daemon.children
        st = children.store(entry["root"])
        last = st.events(entry["run"]).last
        Recovery.not_resumed!(st, entry["run"], message) unless last && last["type"] == "run.not_resumed"
        children.release(entry["key"])
      end

      def say(line) = @out.puts("wf: #{line}")
    end
  end
end
