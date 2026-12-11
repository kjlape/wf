# frozen_string_literal: true

module Wf
  class Waiting
    # Starts the runs that were waiting for a workflow to be trusted (cycle
    # trust-and-step-hooks 09): `wf trust`, the daemon, and whatever else
    # trusts one. The caller trusts it first; #call starts nothing for code
    # that isn't.
    #
    # Each starts at most once, whoever is at it: it's marked `starting`
    # under the store's lock before the daemon is asked, and only one still
    # `waiting` can be. One that went wrong, or whose starter died, is never
    # tried again: two starts would be two sets of agents.
    class Start
      STOPPED = "wf stopped while it was starting"
      CHANGED = "its workflow has changed since"
      OLDER = "the daemon is an older wf" # and doesn't know the op
      LONGEST = 200 # characters of a request or a reason, as shown

      # What became of a run. state: :started (run: its id), :failed (why, and
      # unsure: whether it may have started all the same), :outdated, or
      # :waiting, for the daemon to run. mine: false when some other process
      # started it meanwhile.
      Outcome = Data.define(:project, :workflow, :request, :state, :run, :why, :mine, :unsure) do
        def initialize(unsure: false, **rest) = super

        # The line for the owner; empty for one still waiting.
        def to_s
          case state
          when :started then "wf: #{run} started in the daemon (#{project}, #{shown(workflow)})"
          when :waiting then ""
          else
            "wf: #{unsure ? "may have started" : "not started"} (#{project}, #{shown(workflow)} \"#{shown(request)}\"): #{state == :outdated ? CHANGED : shown(why)}"
          end
        end

        # On one line, with what would move a terminal's cursor spelled out.
        def shown(text)
          text = text.gsub(/\s+/, " ").gsub(/[\p{Cc}\p{Cf}]/) { |c| format("\\u{%X}", c.ord) }
          text.length > LONGEST ? "#{text[0, LONGEST]}…" : text
        end
      end

      # The lines that tell the owner what became of the runs: `wf trust`'s,
      # and the TUI's when it ends before it could say.
      def self.lines(outcomes)
        started, rest = outcomes.partition { |o| o.state == :started }
        waiting, failed = rest.partition { |o| o.state == :waiting }
        older, waiting = waiting.partition { |o| o.why == OLDER }
        lines = started.map(&:to_s)
        if started.size == 1
          lines << "wf: follow it with: wf show #{started[0].run}#{Stores::SEP}#{started[0].project}, or wf tui"
        elsif started.any?
          lines << "wf: follow them with: wf tui"
        end
        lines.concat(failed.map(&:to_s))
        starts = ->(list) { list.size == 1 ? "wf: 1 waiting run starts" : "wf: #{list.size} waiting runs start" }
        lines << "#{starts.(older)} once the daemon is restarted, as it is an older wf (wf daemon restart)" if older.any?
        lines << "#{starts.(waiting)} once the daemon runs (wf daemon start)" if waiting.any?
        lines
      end

      # run_env: what the run gets of the caller's environment (as the start
      # op's env); none, and it gets the daemon's own. ask: the start op, a
      # request to its answer, when that's not over the daemon's socket.
      def initialize(env, clock:, run_env: {}, ask: nil)
        @env = env
        @clock = clock
        @run_env = run_env
        @ask = ask || ->(request) { Daemon::Client.request(env, request) }
        @waiting = Waiting.new(env, clock: clock)
        @trust = Trust.from_env(env)
        @stop = Daemon::StopFlag.new(env)
        @lock = Daemon::Paths.new(env).lock
      end

      # Starts every run waiting for the code with that digest, in every
      # project, one after the other; their Outcomes, and those of any that
      # a process which died was starting.
      # Raises Waiting::Error when the store can't be changed, and
      # Config::Error; the runs not yet started go on waiting.
      def call(digest)
        dead = @waiting.abandon { |request, run| unsure(request, run, STOPPED) }.select { |request, _| request["digest"] == digest }
                       .map { |request, run| outcome(request, run) }
        return dead unless @trust.trusted?(digest)

        seen = @waiting.startable(digest)
        return dead if seen.empty?

        taken = []
        mine = @waiting.starting do
          seen.filter_map { |request, run| start(request, run) || (taken << [request, run]) && nil }
        end
        dead + mine + others(taken)
      end

      # The workflow a run's directory has now (a Bundle); nil when that can't
      # be read, or the directory is another project's by now.
      def code(request, run)
        path = project(request, real(run["dir"]))&.workflow_path
        path && Bundle.read(path)
      rescue StandardError
        nil
      end

      private

      # Where a directory's path leads now.
      def real(dir) = File.realpath(dir)

      # The project a directory is in, if it's the request's still.
      def project(request, dir)
        project = Project.resolve(cwd: dir, env: @env)
        project if project.name == request["project"]
      end

      # The Outcome, or nil when the run is another starter's by now. What's
      # looked at is where its directory's path leads, and that's where it
      # starts, whatever becomes of the path meanwhile.
      def start(request, run)
        if (ran = ran(request, run))
          moved = @waiting.move(request, run, from: "waiting", state: "started", run: ran)
          return moved && outcome(request, moved, mine: false)
        end

        dir, fields = look(request, run)
        if fields
          moved = @waiting.move(request, run, from: "waiting", **fields)
          return moved && outcome(request, moved)
        end
        return outcome(request, run) unless daemon_up?

        # As it is under the lock: what's marked is what's started.
        run = @waiting.claim(request, run) or return
        fields = ask(request, run, dir)
        begin
          @waiting.move(request, run, from: "starting", **fields)
        rescue Waiting::Error, SystemCallError
          nil # it stays starting, so it's never started again
        end
        outcome(request, run.merge(fields.transform_keys(&:to_s)))
      end

      # The id of the run its project's store has for it already, or nil: it
      # was started, though it's waiting by what is kept, which may have come
      # out of a backup. A log says it in its first two lines.
      def ran(request, run)
        id = Waiting.id(request, run)
        store = Store.new(request["root"], clock: @clock)
        store.runs.find do |r|
          File.foreach(store.events_path(r), encoding: "UTF-8").first(2).any? do |line|
            line.include?(id) && JSON.parse(line).dig("payload", "waiting") == id
          end
        rescue SystemCallError, JSON::ParserError
          false
        end
      end

      # Where a run would start now, and why it can't, before asking (nil: it
      # can). The child checks the digest again, on the bytes it runs.
      def look(request, run)
        dir = real(run["dir"])
        project = project(request, dir) or return [dir, { state: "outdated" }]
        path = project.workflow_path or return [dir, failed("no workflow for #{project.name}")]
        [dir, ({ state: "outdated" } unless Bundle.read(path).digest == request["digest"])]
      rescue Config::Error
        raise
      rescue StandardError => e
        [dir, failed(dir ? e.message : "#{run["dir"]} is gone")]
      end

      # Asks the daemon to start a claimed run: its new state.
      def ask(request, run, dir)
        answer = @ask.call("op" => "start_waiting", "waiting" => Waiting.id(request, run), "root" => request["root"], "dir" => dir, "workflow" => run["workflow"],
                           "request" => run["request"], "inputs" => run["inputs"], "env" => @run_env,
                           "digest" => request["digest"])
        return { state: "started", run: answer["run"].to_s } if answer["ok"]

        error = answer["error"].to_s
        return { state: "waiting", why: OLDER } if error.start_with?("unknown op ")

        # The daemon's refusal, or the child's: neither started anything.
        stopping = error.start_with?(Daemon::STOPPING) || (answer["refused"] && @stop.request)
        stopping ? { state: "waiting" } : failed(error)
      rescue Daemon::Client::NotRunning
        { state: "waiting" }
      rescue StandardError => e
        unsure(request, run, e.message)
      end

      # The new state of a run that went wrong as it was being started, such as
      # when the daemon didn't answer. It may start yet, if it hasn't.
      def unsure(request, run, why)
        found = ran(request, run)
        found ? { state: "started", run: found } : { **failed(why), unsure: true }
      end

      def failed(why)
        why = why.dup.force_encoding(Encoding::UTF_8).scrub
        { state: "failed", why: why.lines.first.to_s.chomp.delete_prefix("wf: ") }
      end

      # Runs another starter took, once it's done with them.
      def others(taken)
        return [] if taken.empty?

        now = @waiting.requests
        taken.filter_map do |request, run|
          request = now.find { |r| r["id"] == request["id"] } or next
          run = request["runs"].find { |r| r["id"] == run["id"] } or next
          outcome(request, run, mine: false) if %w[started failed outdated].include?(run["state"])
        end
      end

      # Whether there's a daemon that would start something.
      def daemon_up? = Daemon.lock_held?(@lock) && @stop.request.nil?

      def outcome(request, run, mine: true)
        Outcome.new(project: request["project"], workflow: run["workflow"], request: run["request"],
                    state: run["state"].to_sym, run: run["run"], why: run["why"], mine: mine, unsure: run["unsure"] == true)
      end
    end
  end
end
