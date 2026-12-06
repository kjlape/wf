# frozen_string_literal: true

module Wf
  class Daemon
    # {"op": "resume", "root", "dir", "run", "env", "recover"} (D3): spawns
    # `wf resume <run>` (`--recover` when recover is true, slice 08) for the
    # run in root, from dir; answers once a new run.started is in its log.
    # A child that refuses leaves the registry as it was. A run a child of
    # the daemon holds, or another resume is under way for, is refused
    # (Children#launch checks under its Mutex).
    Server::OPS["resume"] = lambda do |daemon, request|
      root, dir, run = request.values_at("root", "dir", "run")
      unless [root, dir, run].all? { |v| v.is_a?(String) && !v.empty? }
        next { "ok" => false, "error" => "resume: root, dir and run are required" }
      end

      children = daemon.children
      env = Daemon.request_env(request) or next { "ok" => false, "error" => "resume: env must be an object of strings" }
      bound = children.store(root).events(run).find { |e| e["type"] == "workflow.bound" }
      entry = children.entry(run: run, root: root, dir: dir, workflow: bound&.dig("payload", "workflow"), env: env)
      argv = ["resume", run, *("--recover" if request["recover"] == true)]
      children.launch(entry, argv, env: env, keep_previous: true)
    end
  end
end
