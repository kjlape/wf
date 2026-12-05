# frozen_string_literal: true

module Wf
  class Daemon
    # {"op": "status"} (D3). held is [] until 05's registry; herdr is
    # "unknown" until 08 waits for it; stopping is the graceful stop
    # under way ({id, why}, 09) or nil.
    Server::OPS["status"] = lambda do |daemon, _request|
      { "ok" => true, "pid" => daemon.pid, "version" => VERSION, "started_at" => daemon.started_at,
        "herdr" => "unknown", "stopping" => daemon.stop_request, "held" => [] }
    end
  end
end
