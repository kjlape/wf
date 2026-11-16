# frozen_string_literal: true

require "test_helper"
require "json"

# The herdr adapter against a scripted `herdr` CLI (no herdr needed).
class HerdrAdapterTest < Minitest::Test
  class ScriptedShell
    attr_reader :calls

    def initialize(&responder)
      @responder = responder
      @calls = []
    end

    def call(*args)
      @calls << args
      out = @responder.call(args)
      return out if out.is_a?(Array)

      [JSON.generate(out), "", 0]
    end
  end

  def err(code) = ["", JSON.generate("error" => { "code" => code, "message" => code }), 1]

  def status_json(compatible: true, stale: false)
    { "client" => { "version" => "0.9.5", "protocol" => 22 },
      "server" => { "running" => true, "version" => "0.9.1", "protocol" => 22, "compatible" => compatible,
                    "endpoint_compatible" => compatible, "server_binary_stale" => stale } }
  end

  def adapter(shell, env: { "HERDR_ENV" => "1", "HERDR_WORKSPACE_ID" => "w1" })
    Wf::Adapters::Herdr.new(env: env, invocation_dir: Dir.pwd, shell: shell)
  end

  def test_bind_refuses_an_incompatible_server_and_warns_on_a_stale_one
    a = adapter(ScriptedShell.new { status_json(compatible: false) })
    assert_match(/not compatible/, assert_raises(Wf::Adapter::Error) { a.bind! }.message)

    a = adapter(ScriptedShell.new { status_json(stale: true) })
    assert_match(/older than the installed client/, a.bind!.first)
    assert_equal "w1", a.workspace
  end

  def test_launch_uses_returned_ids_and_exports_path_on_the_command_line
    shell = ScriptedShell.new do |args|
      case args.first(2)
      when %w[status --json] then status_json
      when %w[tab create] then { "result" => { "tab" => { "tab_id" => "w1:t9" }, "root_pane" => { "pane_id" => "w1:p9" } } }
      when %w[pane run] then ["", "", 0]
      end
    end
    a = adapter(shell)
    a.bind!
    h = a.launch(command: "claude", env: { "WF_RUN" => "r-1", "PATH" => "/wf/exe:/usr/bin" }, cwd: "/w", label: "r-1/dev")
    assert_equal ["w1:t9", "w1:p9"], [h.tab_id, h.pane_id]
    create = shell.calls.find { |c| c.first(2) == %w[tab create] }
    assert_includes create.each_cons(2).to_a, ["--env", "WF_RUN=r-1"]
    refute(create.any? { |x| x.start_with?("PATH=") })
    assert_equal ["pane", "run", "w1:p9", "export PATH='/wf/exe:/usr/bin'; claude"], shell.calls.last
  end

  def test_status_maps_herdr_states_and_latches_a_missed_busy
    state = { "agent" => "claude", "agent_status" => "idle", "state_change_seq" => 5 }
    shell = ScriptedShell.new do |args|
      case args.first(2)
      when %w[agent get] then { "result" => { "agent" => state } }
      when %w[agent prompt] then {}
      end
    end
    a = adapter(shell)
    h = Wf::Adapter::Handle.new("t", "p")
    assert_equal :idle, a.status(h)
    a.send_text(h, "go")
    assert_equal :idle, a.status(h), "no change since the prompt"
    state.merge!("agent_status" => "done", "state_change_seq" => 7) # a whole turn between polls
    assert_equal :busy, a.status(h)
    assert_equal :idle, a.status(h)
    state.merge!("agent_status" => "blocked")
    assert_equal :busy, a.status(h)
    state.delete("agent")
    assert_equal :unknown, a.status(h)
  end

  def test_send_text_falls_back_to_pane_text_for_agents_herdr_did_not_detect
    shell = ScriptedShell.new do |args|
      case args.first(2)
      when %w[agent get] then { "result" => { "agent" => { "agent" => "stub", "state_change_seq" => 1 } } }
      when %w[agent prompt] then err("agent_not_ready")
      else ["", "", 0]
      end
    end
    adapter(shell).send_text(Wf::Adapter::Handle.new("t", "p"), "hello")
    assert_equal [%w[pane send-text p hello], %w[pane send-keys p Enter]], shell.calls.last(2)
  end

  def test_alive_follows_the_foreground_process_not_the_pane
    fg = 10
    shell = ScriptedShell.new do |args|
      next err("pane_not_found") if fg.nil?

      { "result" => { "process_info" => { "foreground_process_group_id" => fg, "shell_pid" => 10 } } }
    end
    a = adapter(shell)
    h = Wf::Adapter::Handle.new("t", "p")
    assert a.alive?(h), "the command may not have started yet"
    fg = 20
    assert a.alive?(h)
    fg = 10
    refute a.alive?(h), "back at the shell prompt: the command exited"
    fg = nil
    refute a.alive?(h)
  end
end
