# frozen_string_literal: true

require_relative "../trust"
require_relative "../adapter"
require_relative "../run_inputs"
require_relative "../agent_env"

module Wf
  module Tui
    # The TUI's n (decision B1): the workflows `wf run` would offer here, and
    # a run started in its own tab of the TUI's host mux (herdr's workspace,
    # or inside tmux a window of the TUI's session), running
    # `<bin>/wf run <workflow> <request>`. The TUI does not wait for it; the
    # run outlives the TUI, and its tab stays open after the command exits.
    module StartRun
      # tab: the tab or window it runs in, or nil with run: the run the daemon
      # started (cycle daemon 12). word: what the mux calls tab ("tab",
      # tmux's "window").
      Ok = Data.define(:workflow, :tab, :run, :word) do
        def initialize(workflow:, tab:, run: nil, word: "tab") = super
      end
      Rejected = Data.define(:message)
      # What the launched run needs to find the same state, trust and owner
      # key as the TUI, and the same default tmux server (TMUX_TMPDIR moves
      # its socket). The agent-only WF_* variables are never passed, nor the
      # caller's TMUX: a run never takes its server from it (multiplexers D18).
      ENV_KEYS = %w[PATH WF_STATE_DIR XDG_STATE_HOME XDG_CONFIG_HOME HERDR_BIN_PATH TMUX_TMPDIR].freeze

      module_function

      # The run's tab env: ENV_KEYS over the whitelisted variables
      # (Config#agent_env), so the run's agents get the TUI's, not whatever
      # the mux keeps (agent env 02a).
      def tab_env(env, agent_env) = AgentEnv.select(env, agent_env).merge(env.slice(*ENV_KEYS))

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

      def call(workflow:, request:, cwd:, env:, adapter:, bin: CLI::BIN_DIR, agent_env: AgentEnv::ALWAYS)
        cmd = begin
          command(bin, workflow, request)
        rescue RunInputs::Error => e
          return Rejected.new(message: "#{e.message}\nwf: no run was started.")
        end
        begin
          adapter.bind!
        rescue Adapter::Error => e
          return unbound(adapter, e, "cd #{quote(cwd)} && #{cmd}")
        end
        handle = adapter.launch(command: cmd, env: tab_env(env, agent_env), cwd: cwd, label: "wf run #{workflow}")
        Ok.new(workflow: workflow, tab: handle.window_id, word: adapter.window_word)
      rescue Adapter::Error => e
        Rejected.new(message: "wf: #{e.message}\nwf: no run was started.")
      end

      # The daemon's `start` (cycle daemon 12), for n while the daemon runs:
      # leading `--input` lines are named inputs, as in command. The daemon's
      # refusal (a stopping one's too) is the rejection; nothing falls back
      # to a tab.
      def via_daemon(workflow:, request:, cwd:, env:, root:)
        inputs, text = RunInputs.parse_text(request)
        answer = daemon(env, "op" => "start", "root" => root, "dir" => cwd, "workflow" => workflow,
                             "inputs" => inputs, "request" => text)
        answer.is_a?(Rejected) ? answer : Ok.new(workflow: workflow, tab: nil, run: answer["run"])
      rescue RunInputs::Error => e
        Rejected.new(message: "#{e.message}\nwf: no run was started.")
      end

      # The daemon's `resume`, for y on a stale run while the daemon runs,
      # after CLI#tui_resume's checks. tab: nil says it is the daemon's.
      def resume_via_daemon(run:, root:, cwd:, env:)
        answer = daemon(env, "op" => "resume", "root" => root, "dir" => cwd, "run" => run)
        answer.is_a?(Rejected) ? answer : ResumeOk.new(run: run, tab: nil)
      end

      # The ok answer, or Rejected with the daemon's error. A daemon that
      # stops answering is a rejection too: it may have started the run.
      def daemon(env, request)
        answer = Daemon::Client.request(env, request.merge("env" => env.slice(*Daemon::ENV_KEYS)))
        answer["ok"] ? answer : Rejected.new(message: answer["error"].to_s)
      rescue Daemon::Client::Down => e
        Rejected.new(message: e.message)
      end

      ResumeOk = Data.define(:run, :tab, :word) do
        def initialize(run:, tab:, word: "tab") = super
      end

      # `wf resume <run>` in its own tab, as `n` starts a run: the TUI does not
      # wait, and the resumed run outlives it. env's WF_STATE_DIR names the
      # run's root (CLI#tui_resume), so the shell hint carries it too.
      def resume(run:, cwd:, env:, adapter:, bin: CLI::BIN_DIR, agent_env: AgentEnv::ALWAYS)
        cmd = "#{quote(File.join(bin, "wf"))} resume #{quote(run)}"
        begin
          adapter.bind!
        rescue Adapter::Error => e
          root = env["WF_STATE_DIR"].to_s.empty? ? "" : "WF_STATE_DIR=#{quote(env["WF_STATE_DIR"])} "
          hint = "cd #{quote(cwd)} && #{root}#{cmd}"
          return unbound(adapter, e, hint)
        end
        handle = adapter.launch(command: cmd, env: tab_env(env, agent_env), cwd: cwd, label: "wf resume #{run}")
        ResumeOk.new(run: run, tab: handle.window_id, word: adapter.window_word)
      rescue Adapter::Error => e
        Rejected.new(message: "wf: #{e.message}\nwf: #{run} was not resumed.")
      end

      # The adapter could not bind: its mux is missing or not running (D24).
      # The owner can still run the command in a shell.
      def unbound(adapter, error, command)
        state = error.is_a?(Adapter::Missing) ? "is not installed" : "is not running"
        Rejected.new(message: "#{adapter.name} #{state}; start it in a shell:\n#{command}\n(#{error.message})")
      end

      def quote(s) = "'#{s.to_s.gsub("'", %q('"'"'))}'"
    end
  end
end
