# frozen_string_literal: true

require_relative "resume"
require_relative "runner"

module Wf
  # The cleanup of a run whose runner never ran it, as `wf clean` runs it
  # (cycle mvp-closeout 01): the bound source, loaded under the trust check,
  # and the workspace, pins, request and inputs the log records. The caller
  # holds the run's lock.
  class LateCleanup
    # It could not be run at all; nothing was recorded, so it is still due.
    class NotRun < StandardError; end

    def initialize(env:, cwd:, trust:, clock:, log:, wf_bin_dir:)
      @env = env
      @cwd = cwd
      @trust = trust
      @clock = clock
      @log = log
      @wf_bin_dir = wf_bin_dir
    end

    # ending: how the run ended. Returns the cleanup.ended payload.
    def call(store, run, ending)
      events = store.events(run)
      recorded = events.find { |e| e["type"] == "run.started" }&.dig("payload", "dir")
      dir = recorded && Dir.exist?(recorded) ? recorded : @cwd
      env = @env.merge("WF_STATE_DIR" => store.root)
      definition, workflow = Resume.bound(store, events, @trust, Project.resolve(cwd: dir, env: env).info)
      runner = Runner.new(store: store, definition: definition, workflow: workflow, adapter: nil, clock: @clock,
                          invocation_dir: dir, wf_bin_dir: @wf_bin_dir, env: env, log: @log)
      runner.clean_up_after(run: run, ending: ending)
    rescue Resume::Refused, Loader::Untrusted, DSL::Error, Config::Error, Git::Error, Store::Error, Runner::Error,
           SystemCallError => e
      raise NotRun, e.message.lines.map(&:strip).join(" ")
    end
  end
end
