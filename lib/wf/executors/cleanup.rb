# frozen_string_literal: true

require_relative "script"

module Wf
  module Executors
    # Runs the workflow's cleanup script once the run is over (cycle
    # mvp-closeout 01): a script step's command, pins, stdin and env, with
    # how the run is ending under "ending". It is not a step: it is recorded
    # as cleanup.started and cleanup.ended, and however it goes it changes
    # nothing about the run. cleanup.ended's ok says whether it worked; one
    # that never ran, or never finished, says why under error.
    class Cleanup < Script
      STEP = "cleanup"
      # Events that mean a run went on working after a cleanup, which is then
      # due again: a runner that died during or after one, then resumed.
      WORK = %w[step.entered turn.started script.started].freeze

      # The payload of the cleanup.ended that covers the log as it stands, or
      # nil when the cleanup is still due.
      def self.finished(events)
        last = events.reverse_each.find do |e|
          e["author"] == Projection::RUNNER && (WORK.include?(e["type"]) || e["type"].start_with?("cleanup."))
        end
        last["payload"] if last && last["type"] == "cleanup.ended"
      end

      # ending: { cause:, reason:, message: }, as run.ended says it. Returns
      # the cleanup.ended payload.
      def call(ending)
        script = @r.definition.script(@r.definition.cleanup.script)
        run_cleanup(script, ending)
      rescue Interrupt
        failed(script, "interrupted")
      rescue StandardError, ScriptError => e
        failed(script, "#{e.class}: #{e.message}")
      end

      private

      def run_cleanup(script, ending)
        step = Step.new(name: STEP, kind: :script, by: script.name).freeze
        cwd = @r.workspace.default_cwd
        command = resolve_command(script, step)
        pinned = @r.pins[script.name] || []
        if (changed = changed_pins(pinned, cwd)).any?
          return failed(script, "not run: #{changed.map { |c| c[:path] }.join(", ")} changed since the run started")
        end

        input = JSON.generate(contract(step, cwd).merge(ending: ending))
        @r.append("cleanup.started", script: script.name, command: command, cwd: cwd, input_ref: @r.blob(input),
                                     pins: pinned)
        @r.say "cleanup: running #{command}"
        res = @r.scripts.call(command: command, cwd: cwd, env: @r.script_env(step), stdin: input,
                              timeout: @r.limits[:turn_timeout])
        record(script, ok: !res.timed_out && res.rc == 0, rc: res.rc, signal: res.signal, timed_out: res.timed_out,
                       truncated: res.truncated, stdout_ref: @r.blob(res.stdout), stderr_ref: @r.blob(res.stderr))
      end

      def failed(script, why) = record(script, ok: false, error: why[0, 300])

      def record(script, **payload)
        ev = @r.append("cleanup.ended", script: script.name, **payload)
        @r.say "cleanup #{script.name} failed (#{Cleanup.why(ev["payload"])})" unless payload[:ok]
        ev["payload"]
      end

      # Why a cleanup.ended that is not ok failed.
      def self.why(ended)
        return ended["error"] if ended["error"]
        return "timed out" if ended["timed_out"]
        return "killed by signal #{ended["signal"]}" if ended["rc"].nil?

        "exit #{ended["rc"]}"
      end
    end
  end
end
