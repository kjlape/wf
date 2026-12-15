# frozen_string_literal: true

require "time"

# Loaded on first use: only reading a workflow's source needs it, and most
# commands do not.
autoload :Prism, "prism"

module Wf
  VERSION = "0.13.1"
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

  # The label this wf was installed with (BUILD's first word: a commit,
  # +dirty, "release" or "homebrew"), or nil from a checkout.
  def self.build
    path = File.join(ROOT, "BUILD")
    File.read(path).split.first if File.file?(path)
  end

  # What the installed shim (bin/install) sets or clears to run wf with its
  # own gems. It saves each one it found as WF_OUTER_<name>.
  SHIM_VARS = %w[GEM_HOME GEM_PATH RUBYOPT RUBYLIB BUNDLE_GEMFILE BUNDLE_BIN_PATH BUNDLER_SETUP
                 BUNDLER_VERSION RUBYGEMS_GEMDEPS].freeze

  # Puts back the Ruby environment the shim overrode, once RubyGems has read
  # wf's own, so the scripts wf runs see the project's (a `rake` that finds
  # the project's gems). A name the shim found unset is unset again.
  def self.restore_outer_env!(env = ENV)
    names = env.delete("WF_SHIM_VARS") or return
    names.split.each { |k| env[k] = env.delete("WF_OUTER_#{k}") }
  end
end

require_relative "wf/clock"
require_relative "wf/ids"
require_relative "wf/store"
require_relative "wf/project"
require_relative "wf/projects"
require_relative "wf/visible"
require_relative "wf/hooks"
require_relative "wf/stores"
require_relative "wf/run_inputs"
require_relative "wf/migrate"
require_relative "wf/skills"
require_relative "wf/definition"
require_relative "wf/bundle"
require_relative "wf/dsl"
require_relative "wf/trust"
require_relative "wf/waiting"
require_relative "wf/waiting/page"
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
require_relative "wf/views/daemon"
require_relative "wf/adapter"
require_relative "wf/adapters/fake"
require_relative "wf/adapters/herdr"
require_relative "wf/muxes"
require_relative "wf/replay"
require_relative "wf/resume"
require_relative "wf/runner"
require_relative "wf/late_cleanup"
require_relative "wf/clean"
require_relative "wf/agree"
require_relative "wf/install"
require_relative "wf/self_update"
require_relative "wf/daemon"
require_relative "wf/cli"
