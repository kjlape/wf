# frozen_string_literal: true

module Wf
  class Daemon
    # {"op": "status"} (D3). held: the registry (05), each run with its
    # child's pid; herdr is "unknown" until 08 waits for it; stopping is nil
    # until 09.
    Server::OPS["status"] = lambda do |daemon, _request|
      { "ok" => true, "pid" => daemon.pid, "version" => VERSION, "started_at" => daemon.started_at,
        "herdr" => daemon.herdr, "stopping" => nil, "held" => daemon.children.registry.all.map { |e| e.slice("run", "root", "project", "dir", "pid", "since") } }
    end
  end
end
