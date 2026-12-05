# frozen_string_literal: true

module Wf
  class Daemon
    # {"op": "status"} (D3). held is [] until 05's registry; herdr is
    # "unknown" until 08 waits for it; stopping is nil until 09.
    Server::OPS["status"] = lambda do |daemon, _request|
      { "ok" => true, "pid" => daemon.pid, "version" => VERSION, "started_at" => daemon.started_at,
        "herdr" => "unknown", "stopping" => nil, "held" => [] }
    end
  end
end
