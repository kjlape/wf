# frozen_string_literal: true

require_relative "signatures"
require_relative "replay"
require_relative "git"

module Wf
  # The checks before `wf resume` takes a run's lock. Each refusal writes
  # nothing: the run is as the dead runner left it.
  module Resume
    class Refused < StandardError; end

    Plan = Struct.new(:definition, :workflow, :events, :owner_key, keyword_init: true)

    module_function

    # load_key: a callable returning the owner key on disk (or nil), called only
    # when the workflow binds an owner. Returns a Plan, or raises Refused
    # (or Loader::Untrusted when the bound source is no longer trusted).
    def prepare(store:, run:, trust:, cwd:, load_key:)
      raise Refused, run ? "wf: no run #{run} in #{store.root}" : "wf: no runs in #{store.root}" unless run && File.exist?(store.events_path(run))

      events = store.events(run)
      state = Signatures.project(events)
      raise Refused, "run #{run} is live: its runner is still running" if store.live?(run)
      raise Refused, "run #{run} ended #{state.state || "before it started"}; only a stale run can be resumed" unless state.running?

      definition, workflow = bound(store, events, trust)
      check_worktree!(events, cwd, run)
      key = check_owner!(definition, events, load_key)
      replay = Replay.new(events)
      if replay.started? && !state.report
        raise Refused, "run #{run} was in step #{replay.name(replay.open)} when its runner died; " \
                       "resuming a started step comes in a later wf"
      end
      Plan.new(definition: definition, workflow: workflow, events: events, owner_key: key)
    end

    # The bound source, loaded under the trust check. Errors still name
    # workflow.rb, as they did in the run.
    def bound(store, events, trust)
      bound = events.find { |e| e["type"] == "workflow.bound" } or raise Refused, "wf: the run has no workflow.bound event"
      p = bound["payload"]
      definition = Loader.load_source(store.blob(p["digest"]), trust: trust, display: "workflow.rb")
      workflow = definition.workflow(p["workflow"]) or
        raise Refused, "wf: the bound workflow.rb has no workflow :#{p["workflow"]}"
      [definition, workflow]
    end

    def check_worktree!(events, cwd, run)
      created = events.find { |e| e["type"] == "worktree.created" } or return
      path = created.dig("payload", "path")
      raise Refused, "run #{run}'s worktree #{path} is gone; it cannot be resumed" unless Dir.exist?(path)

      here = Git.main_worktree(cwd)
      there = Git.main_worktree(path)
      return if here && here == there

      raise Refused, "run #{run}'s worktree #{path} belongs to #{there || "no repository"}, not #{here || cwd}; " \
                     "run wf resume from that repository"
    end

    def check_owner!(definition, events, load_key)
      return unless definition.human?

      key = load_key.call
      raise Refused, "wf: this workflow has a human :owner and there is no owner key. Run: wf owner init" unless key

      bound = events.find { |e| e["type"] == "principal.bound" && e.dig("payload", "role") == Projection::OWNER }
      recorded = bound&.dig("payload", "key_id")
      return key if recorded == key.key_id

      raise Refused, "wf: the owner key #{key.key_id} is not the one this run bound (#{recorded}); it cannot be resumed with it"
    end
  end
end
