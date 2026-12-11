# frozen_string_literal: true

require_relative "store"
require_relative "projects"

module Wf
  # Every project's state root on this machine, read as one store for the
  # inbox and the TUI (cycle decoupling-core 06). The current project's runs
  # keep their ids; another project's run is `<run>@<project>`, so each entry
  # is labeled with where it lives. Reads go to the root that holds the run,
  # and writes go only through #route: one project's answers, blobs and
  # notes never land in another's root.
  class Stores
    SEP = "@"

    # Project roots, the current one first: Stores#root is its root.
    Root = Struct.new(:name, :store, :checkout, :home, keyword_init: true)

    attr_reader :roots

    def self.for(project, env:, clock:)
      home = Root.new(name: project.name, store: Store.new(project.state_root, clock: clock), checkout: project.checkout,
                      home: true)
      others = Projects.new(env).all.reject { |p| Projects.same_root?(p.root, home.store.root) }.map do |p|
        Root.new(name: p.name, store: Store.new(p.root, clock: clock), checkout: p.checkout, home: false)
      end
      new([home, *others])
    end

    # Every noted root on the machine, none of them home, so every run id is
    # <run>@<project>: what the `wf daemon` commands read, from any directory
    # (cycle daemon D10).
    def self.machine(env:, clock:)
      new(Projects.new(env).all.map do |p|
        Root.new(name: p.name, store: Store.new(p.root, clock: clock), checkout: p.checkout, home: false)
      end)
    end

    # [store, run] for a run id as the inbox prints it: a plain id (or nil) is
    # the project's own, found without reading the other roots.
    def self.locate(project, run, env:, clock:)
      return [Store.new(project.state_root, clock: clock), run] unless run.to_s.include?(SEP)

      self.for(project, env: env, clock: clock).route(run)
    end

    def initialize(roots)
      @roots = roots
      @labels = label(roots)
    end

    def root = @roots.first.store.root

    # [store, run] for a run id as #runs lists it.
    def route(run)
      local, sep, name = run.to_s.rpartition(SEP)
      return [@roots.first.store, run] if sep.empty?

      root = @roots.find { |r| @labels[r] == name } or raise Store::Error, "wf: no project #{name} on this machine"
      [root.store, local]
    end

    # The project root a run id is in.
    def root_for(run)
      st, = route(run)
      @roots.find { |r| r.store.equal?(st) }
    end

    # A root's project as run ids spell it after @ (its name, or name#2).
    def label_of(root) = @labels[root]

    # A run of the project root at root_path, as #runs lists it; nil when no
    # root here is at that path, or at another path of the same directory.
    def run_at(root_path, run)
      root = root_path && @roots.find { |r| Projects.same_root?(r.store.root, root_path) }
      root && qualify(root, run)
    end

    def runs = @roots.flat_map { |r| r.store.runs.map { |run| qualify(r, run) } }
    def live_runs = @roots.flat_map { |r| r.store.live_runs.map { |run| qualify(r, run) } }

    def events(run) = on(run) { |st, local| st.events(local) }
    def live?(run) = on(run) { |st, local| st.live?(local) }
    def events_path(run) = on(run) { |st, local| st.events_path(local) }
    def run_lock_path(run) = on(run) { |st, local| st.run_lock_path(local) }

    def not_live_reason(run)
      on(run) { |st, local| st.not_live_reason(local) }&.sub("run #{route(run).last}", "run #{run}")
    end

    def latest_run = runs.max_by { |r| [events(r).first&.fetch("ts", "") || "", r] }

    def blob(sha) = blob_store(sha).blob(sha)
    def blob_path(sha) = blob_store(sha).blob_path(sha)

    private

    # Blobs are content addressed: the first root that has it.
    def blob_store(sha) = @roots.map(&:store).find { |s| File.exist?(s.blob_path(sha)) } || @roots.first.store

    def on(run)
      st, local = route(run)
      yield st, local
    end

    def qualify(root, run) = root.home ? run : "#{run}#{SEP}#{@labels[root]}"

    # A project's label is its name; two roots with one name get #2, #3.
    def label(roots)
      seen = Hash.new(0)
      roots.to_h do |r|
        seen[r.name] += 1
        [r, seen[r.name] == 1 ? r.name : "#{r.name}##{seen[r.name]}"]
      end
    end
  end
end
