# frozen_string_literal: true

module Wf
  class Daemon
    # {"op": "status"} (D3). held: the registry (05), each run with its
    # child's pid; muxes: each registered multiplexer, "waiting" while
    # recovery (08) waits for it, else as it answers now (Daemon#muxes);
    # herdr: muxes["herdr"], kept for older clients; stopping is the
    # graceful stop under way ({id, why}, 09) or nil.
    Server::OPS["status"] = lambda do |daemon, _request|
      muxes = daemon.muxes
      { "ok" => true, "pid" => daemon.pid, "version" => VERSION, "started_at" => daemon.started_at,
        "muxes" => muxes, "herdr" => muxes["herdr"], "stopping" => daemon.stop_request,
        "held" => daemon.children.registry.all.map { |e| e.slice("run", "root", "project", "dir", "pid", "since") } }
    end
  end
end
