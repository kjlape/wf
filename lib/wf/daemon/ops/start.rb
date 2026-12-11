# frozen_string_literal: true

module Wf
  class Daemon
    # {"op": "start", "root", "dir", "workflow", "inputs", "request", "env",
    # "digest"} (D3): the daemon picks the run's id, writes its registry entry, and
    # spawns `wf run <workflow> [--input k=v]... <request>` with
    # WF_DAEMON_RUN=<id>; answers once the child's run.started is in the log.
    # digest, optional: the child runs the workflow only if it is that code.
    # waiting, optional: the waiting run (Waiting.id) that it is.
    Server::OPS["start"] = lambda do |daemon, request|
      root, dir, workflow, text = request.values_at("root", "dir", "workflow", "request")
      unless [root, dir, workflow, text].all? { |v| v.is_a?(String) && !v.empty? }
        next { "ok" => false, "error" => "start: root, dir, workflow and request are required" }
      end

      env = Daemon.request_env(request) or next { "ok" => false, "error" => "start: env must be an object of strings" }
      inputs = request["inputs"] || {}
      unless inputs.is_a?(Hash) && inputs.all? { |k, v| k.is_a?(String) && v.is_a?(String) }
        next { "ok" => false, "error" => "start: inputs must be an object of strings" }
      end
      digest = request["digest"]
      unless digest.nil? || (digest.is_a?(String) && digest.match?(Trust::DIGEST))
        next { "ok" => false, "error" => "start: digest must be a sha256 digest" }
      end

      children = daemon.children
      argv = ["run", workflow, *RunInputs.to_args(inputs), text]
      entry = children.reserve(root: root, dir: dir, workflow: workflow, env: env)
      begin
        own = { "WF_DAEMON_RUN" => entry["run"], Daemon::EXPECT_DIGEST => digest, Daemon::WAITING_RUN => request["waiting"] }.compact
        answer = children.launch(entry, argv, env: env.merge(own))
      rescue StandardError
        children.release(children.registry.key(root, entry["run"])) # the reservation, unless a child holds it
        raise
      end
      answer["ok"] ? answer.merge("project" => entry["project"]) : answer
    end

    # {"op": "start_waiting", ...}: start, for a run that waited for its
    # workflow to be trusted, and only at the code that was. An op of its own,
    # so that a daemon which doesn't know of digests starts nothing.
    Server::OPS["start_waiting"] = lambda do |daemon, request|
      digest, waiting = request.values_at("digest", "waiting")
      unless digest.is_a?(String) && waiting.is_a?(String) && waiting.match?(Waiting::FULL_ID)
        next { "ok" => false, "error" => "start_waiting: digest and waiting are required" }
      end

      Server::OPS["start"].call(daemon, request)
    end
  end
end
