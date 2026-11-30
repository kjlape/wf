# frozen_string_literal: true

require_relative "../trust"
require_relative "../adapter"
require_relative "../run_inputs"

module Wf
  module Tui
    # The TUI's n (decision B1): the workflows `wf run` would offer here, and
    # a run started in its own tab of the repo's herdr workspace, running
    # `<bin>/wf run <workflow> <request>`. The TUI does not wait for it; the
    # run outlives the TUI, and its tab stays open after the command exits.
    module StartRun
      Ok = Data.define(:workflow, :tab)
      Rejected = Data.define(:message)
      # What the launched run needs to find the same state, trust and owner
      # key as the TUI. The agent-only WF_* variables are never passed.
      ENV_KEYS = %w[PATH WF_STATE_DIR XDG_STATE_HOME XDG_CONFIG_HOME HERDR_BIN_PATH].freeze

      module_function

      # App::Workflows from loading workflow.rb as `wf run` does: its
      # workflows in file order and the inputs each declares, untrusted, or
      # the load error verbatim.
      def workflows(path, trust, project: nil)
        workflows = Loader.load_file(path, trust: trust, project: project).workflows
        App::Workflows.new(names: workflows.keys.map(&:to_s), error: nil,
                           inputs: workflows.to_h { |name, w| [name.to_s, w.inputs] })
      rescue Loader::Untrusted
        App::Workflows.new(names: nil, error: nil, untrusted: true)
      rescue DSL::Error => e
        App::Workflows.new(names: [], error: e.message)
      end

      # Leading `--input name=value` lines of the request are named inputs.
      def command(bin, workflow, request)
        inputs, request = RunInputs.parse_text(request)
        flags = RunInputs.to_args(inputs).map { |w| w == RunInputs::FLAG ? w : quote(w) }
        [quote(File.join(bin, "wf")), "run", quote(workflow), *flags, quote(request)].join(" ")
      end

      def call(workflow:, request:, cwd:, env:, adapter:, bin: CLI::BIN_DIR)
        cmd = begin
          command(bin, workflow, request)
        rescue RunInputs::Error => e
          return Rejected.new(message: "#{e.message}\nwf: no run was started.")
        end
        begin
          adapter.bind!
        rescue Adapter::Error => e
          return Rejected.new(message: "herdr is not running; start it in a shell:\ncd #{quote(cwd)} && #{cmd}\n(#{e.message})")
        end
        handle = adapter.launch(command: cmd, env: env.slice(*ENV_KEYS), cwd: cwd, label: "wf run #{workflow}")
        Ok.new(workflow: workflow, tab: handle.tab_id)
      rescue Adapter::Error => e
        Rejected.new(message: "wf: #{e.message}\nwf: no run was started.")
      end

      ResumeOk = Data.define(:run, :tab)

      # `wf resume <run>` in its own tab, as `n` starts a run: the TUI does not
      # wait, and the resumed run outlives it. env's WF_STATE_DIR names the
      # run's root (CLI#tui_resume), so the shell hint carries it too.
      def resume(run:, cwd:, env:, adapter:, bin: CLI::BIN_DIR)
        cmd = "#{quote(File.join(bin, "wf"))} resume #{quote(run)}"
        begin
          adapter.bind!
        rescue Adapter::Error => e
          root = env["WF_STATE_DIR"].to_s.empty? ? "" : "WF_STATE_DIR=#{quote(env["WF_STATE_DIR"])} "
          hint = "cd #{quote(cwd)} && #{root}#{cmd}"
          return Rejected.new(message: "herdr is not running; start it in a shell:\n#{hint}\n(#{e.message})")
        end
        handle = adapter.launch(command: cmd, env: env.slice(*ENV_KEYS), cwd: cwd, label: "wf resume #{run}")
        ResumeOk.new(run: run, tab: handle.tab_id)
      rescue Adapter::Error => e
        Rejected.new(message: "wf: #{e.message}\nwf: #{run} was not resumed.")
      end

      def quote(s) = "'#{s.to_s.gsub("'", %q('"'"'))}'"
    end
  end
end
