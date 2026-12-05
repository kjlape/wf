# frozen_string_literal: true

module Wf
  class Daemon
    # {"op": "stop", "id", "why"} (D3): from now on start and resume are
    # refused, and the daemon exits 0 once it has no child left. The runs
    # pause themselves, through the stop request `wf daemon stop` wrote (D5).
    # held: how many children the daemon still has.
    Server::OPS["stop"] = lambda do |daemon, request|
      daemon.request_stop(id: request["id"], why: request["why"])
      { "ok" => true, "held" => daemon.children.count }
    end
  end
end
