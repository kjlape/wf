# frozen_string_literal: true

module Wf
  class Daemon
    module Commands
      # `wf daemon resume <run> | --all`: paused runs carried on in the daemon,
      # from the directory each started in, whether a terminal or the daemon
      # ran it before (cycle daemon 10). The class methods are the entry
      # points for restart (resume what its stop paused) and the TUI.
      class Resume
        class Refused < StandardError; end

        USAGE = "usage: wf daemon resume <run> | --all"
        STOPPING = "wf: wf is stopping; wf daemon start first"
        DOWN = "wf: the daemon is not running; wf daemon start"
        ERRORS = [Wf::Resume::Refused, Store::Error, Loader::Untrusted, DSL::Error, Git::Error, OwnerKey::Error,
                  Project::NoWorkflow, Config::Error, Client::Down].freeze

        # Paused runs on stores, oldest pause first: [[qrun, paused], ...],
        # paused as the projection has it ({at:, by:, why:, stop:, waiting:,
        # seq:}). A block keeps only the runs it is true for, e.g.
        # `{ |p| p[:stop] == id }` for what one stop paused.
        def self.paused(stores, &keep)
          rows = stores.runs.filter_map do |qrun|
            s = Signatures.project(stores.events(qrun))
            [qrun, s.paused] if s.state == :paused && (keep.nil? || keep.call(s.paused))
          rescue Store::Error
            nil # one unreadable log does not hide the other runs
          end
          rows.sort_by { |qrun, p| [p[:at].to_s, qrun] }
        end

        # What every resume needs: no stop requested, a daemon to resume in.
        def self.ready!(env)
          raise Refused, STOPPING if StopFlag.new(env).request
          raise Refused, DOWN unless Daemon.lock_held?(Paths.new(env).lock)
        end

        # Resumes one paused run (<run>@<project>, or a plain id unique on the
        # machine) in the daemon, after wf resume's checks. Returns its
        # qualified id; raises Refused with a line for the owner.
        def self.resume(stores, run, env:)
          qrun = qualify(stores, run)
          s = Signatures.project(stores.events(qrun))
          unless s.state == :paused
            raise Refused, "wf: #{qrun} is #{state_of(stores, qrun, s)}; only a paused run is resumed here " \
                           "(a stale one: wf resume --background)"
          end

          t = Wf::Resume.target(stores, qrun)
          Wf::Resume.prepare(store: t.store, run: t.run, trust: Trust.from_env(env), cwd: t.dir,
                             project: Project.resolve(cwd: t.dir, env: env.merge("WF_STATE_DIR" => t.store.root)).info,
                             load_key: -> { OwnerKey.load(OwnerKey.dir(env)) })
          answer = Client.request(env, { "op" => "resume", "root" => t.store.root, "dir" => t.dir, "run" => t.run,
                                         "env" => env.slice(*ENV_KEYS), "recover" => false })
          raise Refused, line(answer["error"]) unless answer["ok"]

          qrun
        rescue *ERRORS => e
          raise Refused, line(e.message)
        end

        def self.qualify(stores, run)
          if run.include?(Stores::SEP)
            return run if File.exist?(stores.events_path(run))

            raise Refused, "wf: no run #{run} on this machine"
          end
          found = stores.runs.select { |q| q.rpartition(Stores::SEP).first == run }
          raise Refused, "wf: no run #{run} on this machine" if found.empty?
          raise Refused, "wf: run #{run} is in more than one project (#{found.join(", ")}); name one" if found.size > 1

          found.first
        end

        def self.state_of(stores, qrun, s)
          return s.state || "not started" unless s.running?

          stores.live?(qrun) ? "live" : "stale"
        end

        def self.line(message) = message.to_s.start_with?("wf: ") ? message.to_s : "wf: #{message}"

        private_class_method :qualify, :state_of, :line

        def initialize(ctx)
          @ctx = ctx
        end

        def call(args)
          if args == ["--all"]
            resume_paused
          elsif args.size == 1 && !args.first.start_with?("-")
            resume_one(args.first)
          else
            @ctx.err.puts USAGE
            64
          end
        end

        # Every paused run the block keeps (all of them without one), oldest
        # pause first, each on its own: one line for those resumed, one per
        # refusal. Exit 1 if any was refused.
        def resume_paused(&keep)
          self.class.ready!(@ctx.env)
          stores = machine
          runs = self.class.paused(stores, &keep).map(&:first)
          return @ctx.out.puts("wf: no runs are paused") || 0 if runs.empty?

          resumed = []
          refused = runs.reject do |qrun|
            resumed << self.class.resume(stores, qrun, env: @ctx.env)
          rescue Refused => e
            @ctx.err.puts "wf: #{qrun} not resumed: #{e.message.delete_prefix("wf: ")}"
            true
          end
          unless resumed.empty?
            @ctx.out.puts "wf: resumed #{resumed.size} #{resumed.size == 1 ? "run" : "runs"} (#{resumed.join(", ")})"
          end
          refused.empty? ? 0 : 1
        rescue Refused => e
          @ctx.err.puts e.message
          1
        end

        private

        def resume_one(run)
          self.class.ready!(@ctx.env)
          @ctx.out.puts "wf: resumed #{self.class.resume(machine, run, env: @ctx.env)}"
          0
        rescue Refused => e
          @ctx.err.puts e.message
          1
        end

        def machine = Stores.machine(env: @ctx.env, clock: @ctx.clock)
      end
    end
  end
end
