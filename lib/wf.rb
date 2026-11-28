# frozen_string_literal: true

require "time"

module Wf
  VERSION = "0.2.0"
  ROOT = File.expand_path("..", __dir__)

  # `wf --version`: the version and, installed, the build bin/install wrote
  # (commit and time); from a checkout, the checkout.
  def self.version_line
    build = File.join(ROOT, "BUILD")
    if File.file?(build)
      sha, at = File.read(build).split
      "wf #{VERSION} (#{sha}, installed #{at})"
    else
      "wf #{VERSION} (checkout #{ROOT})"
    end
  end
end

require_relative "wf/clock"
require_relative "wf/ids"
require_relative "wf/store"
require_relative "wf/project"
require_relative "wf/projects"
require_relative "wf/stores"
require_relative "wf/run_inputs"
require_relative "wf/definition"
require_relative "wf/bundle"
require_relative "wf/dsl"
require_relative "wf/trust"
require_relative "wf/projection"
require_relative "wf/owner_key"
require_relative "wf/signatures"
require_relative "wf/render"
require_relative "wf/write_path"
require_relative "wf/answer"
require_relative "wf/reply"
require_relative "wf/actions/reply"
require_relative "wf/actions/dismiss"
require_relative "wf/views/inbox"
require_relative "wf/views/run"
require_relative "wf/views/runs"
require_relative "wf/adapter"
require_relative "wf/adapters/fake"
require_relative "wf/adapters/herdr"
require_relative "wf/replay"
require_relative "wf/resume"
require_relative "wf/runner"
require_relative "wf/clean"
require_relative "wf/agree"
require_relative "wf/cli"
