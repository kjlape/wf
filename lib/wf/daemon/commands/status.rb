# frozen_string_literal: true

require "time"

module Wf
  class Daemon
    module Commands
      # `wf daemon status`: the daemon, each multiplexer (only herdr from a
      # daemon before cycle multiplexers), each inbox hook's health, and every
      # live and paused run on the machine. Exit 3 when the daemon is not running.
      class Status
        NOT_RUNNING = "daemon    not running (wf daemon start; wf daemon install to start it at boot)"

        def initialize(ctx)
          @ctx = ctx
        end

        def call(args)
          unless args.empty?
            @ctx.err.puts "usage: wf daemon status"
            return 64
          end

          answer = begin
            Client.request(@ctx.env, { "op" => "status" }, timeout: 2)
          rescue Client::Down
            @ctx.out.puts NOT_RUNNING
            return 3
          end
          print(answer)
          0
        end

        private

        def print(answer)
          now = @ctx.clock.now
          build = Version.build_for(@ctx.env, answer["pid"])
          note = Version.note(answer["version"], build: build)
          @ctx.out.puts "daemon    #{state(answer, now)} (wf #{Version.label(answer["version"], build)}, " \
                        "pid #{answer["pid"]}#{"; #{note}" if note})"
          (answer["muxes"] || { "herdr" => answer["herdr"] }).each { |kind, said| @ctx.out.puts "#{kind.ljust(10)}#{said}" }
          @ctx.out.puts "hooks     #{hooks(now)}"
          @ctx.out.puts "agents    #{agents(answer["pid"])}"
          live, paused = runs(answer["held"] || [], now)
          @ctx.out.puts "runs      #{live.size} live, #{paused.size} paused"
          (live + paused).each { |line| @ctx.out.puts "  #{line}" }
        end

        # Each hook's Hooks::Health#summary, read from its state file, so it
        # needs no poller (inbox hooks 11); the details are in `wf hooks`.
        def hooks(now)
          hooks = Config.load(@ctx.env).hooks
          return Hooks::Health::NONE if hooks.empty?

          hooks.map do |h|
            "#{h.name} #{Hooks::Health.new(Hooks::State.read(h.name, @ctx.env), now: now).summary}"
          end.join(", ")
        rescue Config::Error
          Hooks::Health::CONFIG_ERROR
        end

        # The agent variables the daemon recorded at boot (EnvRecord), or
        # that it recorded none (a daemon from before Agent env).
        def agents(pid)
          record = EnvRecord.new(@ctx.paths).read
          return EnvRecord.summary(record) if record && record["pid"] == pid

          "not recorded (wf daemon restart records them)"
        end

        # "running since <when>", or "stopping (<why>)" during a stop (09).
        def state(answer, now)
          stop = answer["stopping"] or return "running since #{since(answer["started_at"], now)}"
          stop["why"].to_s.empty? ? "stopping" : "stopping (#{stop["why"]})"
        end

        def since(started_at, now)
          t = Time.iso8601(started_at).localtime
          t.strftime(t.to_date == now.localtime.to_date ? "%H:%M" : "%Y-%m-%d %H:%M")
        end

        # [live lines, paused lines], newest run first.
        def runs(held, now)
          stores = Stores.machine(env: @ctx.env, clock: @ctx.clock)
          held = held.to_set { |h| [h["root"], h["run"]] }
          rows = stores.runs.filter_map do |run|
            events = stores.events(run)
            s = Signatures.project(events)
            live = s.running? && stores.live?(run)
            next unless live || s.state == :paused

            store, local = stores.route(run)
            [events.first&.fetch("ts", "").to_s, s.state == :paused,
             Views::Daemon.run_line(run, s, events, now: now, held: held.include?([store.root, local]))]
          rescue Store::Error
            nil # one unreadable log does not hide the other runs
          end
          rows = rows.sort_by { |ts, _, line| [ts, line] }.reverse
          rows.partition { |_, paused, _| !paused }.map { |part| part.map(&:last) }
        end
      end
    end
  end
end
