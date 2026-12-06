# frozen_string_literal: true

require "json"
require "digest"

module Wf
  module Executors
    # Executes a step performed by a script. Contract: JSON in on stdin (with
    # the step's input: under "input", when it has one); the
    # exit code picks the exit (0 done, 2 escalate, anything else failed);
    # stdout, in full, is the step's result text. The runner authors the
    # step.reported, so the step ends on the same event as an agent step.
    class Script
      def initialize(runner)
        @r = runner
      end

      def call(step)
        ran = execute(step)
        return ran if ran.is_a?(Runner::Reported)

        res = ran.result
        exit_name = if res.timed_out then "failed"
                    elsif res.rc.zero? then DONE
                    elsif res.rc == 2 then "escalate"
                    else "failed"
                    end
        report(step, exit_name, ran.text)
      end

      # What one run of a script step's command gave: its command, the
      # ScriptRunner result, and the text, with a timeout said.
      Ran = Struct.new(:command, :result, :text, keyword_init: true)

      # Runs the step's script and records it (script.started, script.ended).
      # Returns a Ran, or the escalate report when a pinned file changed and
      # nothing ran.
      def execute(step)
        cwd = @r.workspace.default_cwd
        script = @r.definition.script(step.by)
        command = resolve_command(script, step)
        pinned = @r.pins[script.name] || []
        if (changed = changed_pins(pinned, cwd)).any?
          @r.append("script.refused", step: step.name, command: command, changed: changed)
          lines = changed.map { |c| "#{c[:path]} (pinned #{c[:expected][0, 12]}, now #{c[:actual]&.slice(0, 12) || "missing"})" }
          return report(step, "escalate", "wf: not run: #{lines.join(", ")} changed since the run started.\n")
        end

        input = JSON.generate(contract(step, cwd))
        timeout = @r.turn_timeout_for(step)
        @r.append("script.started", step: step.name, command: command, cwd: cwd, input_ref: @r.blob(input),
                                    pins: pinned)
        @r.say "step #{step.name}: running #{command}"
        res = @r.scripts.call(command: command, cwd: cwd, env: @r.script_env(step), stdin: input, timeout: timeout)
        @r.append("script.ended", step: step.name, rc: res.rc, signal: res.signal, timed_out: res.timed_out,
                                  truncated: res.truncated, stdout_ref: @r.blob(res.stdout),
                                  stderr_ref: @r.blob(res.stderr))
        text = res.stdout
        text += "\n[wf: #{command} timed out after #{timeout}s]\n" if res.timed_out
        Ran.new(command: command, result: res, text: text)
      end

      def report(step, exit_name, text)
        ev = @r.append("step.reported", step: step.name, exit: exit_name, text_ref: @r.blob(text))
        Runner::Reported.new(exit: exit_name, cause_ref: ev["id"], turn: 0, text_ref: ev["payload"]["text_ref"])
      end

      private

      def resolve_command(script, step)
        command = @r.resolve_value(script.run, @r.launch_context(role: nil, step: step))
        raise Runner::Error, "step :#{step.name}: run: resolved to an empty command" if command.to_s.strip.empty?

        command
      end

      # What a script reads on stdin.
      def contract(step, cwd)
        contract = { run: @r.run, workflow: @r.workflow.name, step: step.name, request: @r.request,
                     worktree: @r.workspace.root, cwd: cwd }
        contract.merge!(@r.commit_now || {})
        contract[:input] = plain(step.input) if step.input
        contract[:inputs] = @r.inputs unless @r.inputs.empty?
        contract
      end

      # A Result in input: reaches the script as its step, exit and the path
      # of its text, not the text itself (cycle prompt-shaping 03, decision D).
      def plain(value)
        case value
        when Result
          c = @r.accepted_report(value.ref)
          { step: value.step, exit: value.exit, text_path: c && @r.store.blob_path(c["text_ref"]) }
        when Hash then value.transform_values { |v| plain(v) }
        when Array then value.map { |v| plain(v) }
        else value
        end
      end

      def changed_pins(pinned, cwd)
        pinned.filter_map do |pin|
          file = File.expand_path(pin[:path], cwd)
          actual = File.file?(file) ? Digest::SHA256.file(file).hexdigest : nil
          { path: pin[:path], expected: pin[:sha256], actual: actual } unless actual == pin[:sha256]
        end
      end
    end
  end
end
