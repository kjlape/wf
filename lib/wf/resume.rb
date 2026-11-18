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
      check_worktree!(definition, events, cwd, run)
      check_setup!(definition, events, cwd, run)
      key = check_owner!(definition, events, load_key)
      replay = Replay.new(events)
      if replay.started? && !state.report && !agent_turn?(replay, state)
        raise Refused, "run #{run} was in step #{replay.name(replay.open)} when its runner died; " \
                       "resuming a started step comes in a later wf"
      end
      Plan.new(definition: definition, workflow: workflow, events: events, owner_key: key)
    end

    # The open step's started work is an agent's turn (which 02 adopts), not a
    # script or an owner's.
    def agent_turn?(replay, state)
      turn = replay.open_turn
      replay.open.dig("payload", "script") != true && turn && !state.principals.key?(turn[:role]) &&
        replay.started_by_turn?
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

    def check_worktree!(definition, events, cwd, run)
      created = events.find { |e| e["type"] == "worktree.created" }
      unless created
        return unless definition.worktree

        raise Refused, "run #{run} died before its worktree was created; start a fresh wf run"
      end
      path = created.dig("payload", "path")
      raise Refused, "run #{run}'s worktree #{path} is gone; it cannot be resumed" unless Dir.exist?(path)

      here = Git.main_worktree(cwd)
      there = Git.main_worktree(path)
      return if here && here == there

      raise Refused, "run #{run}'s worktree #{path} belongs to #{there || "no repository"}, not #{here || cwd}; " \
                     "run wf resume from that repository"
    end

    # A runner that died during setup, before its first step, may have left it
    # half done. Steps would then run unpinned (or unbound); say so instead.
    def check_setup!(definition, events, cwd, run)
      return if events.any? { |e| e["type"] == "step.entered" }

      if definition.human? && events.none? { |e| e["type"] == "principal.bound" }
        raise Refused, "run #{run} died before its owner was bound; start a fresh wf run"
      end
      root = events.find { |e| e["type"] == "worktree.created" }&.dig("payload", "path")
      dir = root ? File.join(root, subdir(cwd)) : cwd
      pinned = events.select { |e| e["type"] == "script.pinned" }.map { |e| e.dig("payload", "script") }
      missing = definition.scripts.select { |s| !pinned.include?(s.name) && !Runner.pin_files(s, dir).empty? }
      return if missing.empty?

      raise Refused, "run #{run} died while pinning scripts (#{missing.map(&:name).join(", ")} unpinned); start a fresh wf run"
    end

    # cwd relative to its repository's top level, as bind computes it.
    def subdir(cwd)
      top = Git.toplevel(cwd) or return ""
      File.realpath(cwd).delete_prefix(top).delete_prefix("/")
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
