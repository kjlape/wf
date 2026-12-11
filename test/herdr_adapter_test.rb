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
    assert_equal ["w1:t9", "w1:p9"], [h.window_id, h.pane_id]
    create = shell.calls.find { |c| c.first(2) == %w[tab create] }
    assert_includes create.each_cons(2).to_a, ["--env", "WF_RUN=r-1"]
    refute(create.any? { |x| x.start_with?("PATH=") })
    assert_equal ["pane", "run", "w1:p9", "export PATH='/wf/exe:/usr/bin'; claude"], shell.calls.last
  end

  def test_group_opens_the_worktree_as_a_linked_workspace_and_drops_its_shell_tab
    shell = ScriptedShell.new do |args|
      case args.first(2)
      when %w[worktree open]
        { "result" => { "already_open" => false, "workspace" => { "workspace_id" => "w7" },
                        "tab" => { "tab_id" => "w7:t1" }, "root_pane" => { "pane_id" => "w7:p1" } } }
      when %w[tab create] then { "result" => { "tab" => { "tab_id" => "w7:t2" }, "root_pane" => { "pane_id" => "w7:p2" } } }
      else ["", "", 0]
      end
    end
    a = adapter(shell)
    assert_includes a.capabilities, :group
    assert_equal "w7", a.group(path: "/r/.wf/worktrees/r-1", repo: "/r", label: "r-1")
    assert_equal %w[worktree open --cwd /r --path /r/.wf/worktrees/r-1 --label r-1 --no-focus], shell.calls.last
    a.launch(command: "claude", env: {}, cwd: "/r/.wf/worktrees/r-1", label: "r-1/dev", group: "w7")
    assert_equal "w7", shell.calls.find { |c| c.first(2) == %w[tab create] }[3]
    assert_equal %w[tab close w7:t1], shell.calls.last
    a.launch(command: "claude", env: {}, cwd: "/x", label: "r-1/rev", group: "w7")
    assert_equal 1, shell.calls.count { |c| c.first(2) == %w[tab close] }, "the shell tab is closed only once"
  end

  def test_launch_refuses_a_tab_herdr_opened_somewhere_else
    shell = ScriptedShell.new do |args|
      case args.first(2)
      when %w[tab create]
        { "result" => { "tab" => { "tab_id" => "w1:t3" }, "root_pane" => { "pane_id" => "w1:p3", "cwd" => "/home/someone" } } }
      else ["", "", 0]
      end
    end
    err = assert_raises(Wf::Adapter::Error) do
      adapter(shell).launch(command: "claude", env: {}, cwd: "/nonexistent/worktree", label: "r-1/dev")
    end
    assert_match(%r{opened the tab in /home/someone instead of /nonexistent/worktree}, err.message)
    assert_equal %w[tab close w1:t3], shell.calls.last
    refute(shell.calls.any? { |c| c.first(2) == %w[pane run] }, "the agent was started")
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

  # resume 02: a pane an earlier runner launched has no start-up grace.
  def test_an_adopted_pane_at_the_shell_is_not_alive_but_a_new_one_still_is
    fg = 10
    shell = ScriptedShell.new { { "result" => { "process_info" => { "foreground_process_group_id" => fg, "shell_pid" => 10 } } } }
    a = adapter(shell)
    adopted = Wf::Adapter::Handle.new("t", "adopted")
    fresh = Wf::Adapter::Handle.new("t", "fresh")
    a.adopt(adopted)
    refute a.alive?(adopted), "an adopted pane showing the shell has no agent"
    assert a.alive?(fresh), "a new pane keeps the grace"
    fg = 20
    assert a.alive?(adopted)
  end

  # daemon 04: after a reboot herdr shows the shell for a moment before the
  # agent is back; a resume waits for the agent's own process, with a grace.
  class FakeTime
    attr_reader :now, :slept

    def initialize
      @now = 100.0
      @slept = []
    end

    def sleep(s)
      @slept << s
      @now += s
    end
  end

  def waiting_adapter(shell, time = FakeTime.new)
    Wf::Adapters::Herdr.new(env: {}, invocation_dir: Dir.pwd, shell: shell,
                            sleep: time.method(:sleep), now: -> { time.now })
  end

  def foreground(*names, shell_pid: 10)
    procs = names.map.with_index { |n, i| { "name" => n, "argv" => [n], "pid" => 20 + i } }
    fg = names.empty? ? shell_pid : 20
    { "result" => { "process_info" => { "foreground_process_group_id" => fg, "foreground_processes" => procs,
                                        "shell_pid" => shell_pid } } }
  end

  def restoring_shell(panes)
    ScriptedShell.new do |args|
      case args.first(2)
      when %w[tab get] then { "result" => { "tab" => { "tab_id" => args[2] } } }
      when %w[pane process-info]
        r = panes.shift
        r.is_a?(Symbol) ? err(r.to_s) : r
      end
    end
  end

  def test_await_agent_waits_through_the_shell_until_the_agent_is_back
    shell = restoring_shell([foreground, foreground, foreground, foreground("claude")])
    time = FakeTime.new
    h = Wf::Adapter::Handle.new("w1:t1", "w1:p1")
    assert_equal :back, waiting_adapter(shell, time).await_agent(h, command: "claude --model sonnet", grace: 15)
    assert_equal [0.5, 0.5, 0.5], time.slept
    refute(shell.calls.any? { |c| c.first(2) == %w[agent get] }, "agent_status is not read")
  end

  def test_await_agent_gives_up_on_a_pane_still_at_the_shell_after_the_grace
    time = FakeTime.new
    shell = restoring_shell(Array.new(100) { foreground })
    h = Wf::Adapter::Handle.new("w1:t1", "w1:p1")
    assert_equal :lost, waiting_adapter(shell, time).await_agent(h, command: "claude", grace: 15)
    assert_in_delta 15, time.slept.sum, 0.5
  end

  def test_await_agent_wants_the_launched_agent_not_any_foreground
    shell = restoring_shell(Array.new(100) { foreground("bash") })
    h = Wf::Adapter::Handle.new("w1:t1", "w1:p1")
    assert_equal :lost, waiting_adapter(shell).await_agent(h, command: "pi --session s", grace: 2)
  end

  def test_await_agent_takes_any_foreground_when_the_command_names_no_single_agent
    shell = restoring_shell([foreground, foreground("bash")])
    h = Wf::Adapter::Handle.new("w1:t1", "w1:p1")
    assert_equal :back, waiting_adapter(shell).await_agent(h, command: "export X=1; claude", grace: 15)
  end

  def test_await_agent_matches_the_agent_by_its_argv_too
    procs = [{ "name" => "node", "argv" => ["/usr/local/bin/pi", "--session", "s"], "pid" => 20 }]
    info = { "result" => { "process_info" => { "foreground_process_group_id" => 20, "foreground_processes" => procs,
                                               "shell_pid" => 10 } } }
    h = Wf::Adapter::Handle.new("w1:t1", "w1:p1")
    assert_equal :back, waiting_adapter(restoring_shell([info])).await_agent(h, command: "pi", grace: 15)
  end

  # Review: an agent launched through a launcher never shows the command's own
  # name. A non-shell foreground held over two polls is the agent.
  def launched_via(*procs)
    procs = procs.map.with_index { |(name, *argv), i| { "name" => name, "argv" => argv, "pid" => 20 + i } }
    { "result" => { "process_info" => { "foreground_process_group_id" => 20, "foreground_processes" => procs,
                                        "shell_pid" => 10 } } }
  end

  def test_await_agent_takes_a_launcher_held_agent_once_it_holds_the_foreground_for_two_polls
    h = Wf::Adapter::Handle.new("w1:t1", "w1:p1")
    {
      "npx some-agent" => launched_via(["node", "node", "/usr/lib/node_modules/npm/bin/npx-cli.js", "some-agent"]),
      "./bin/wrapper --flag" => launched_via(%w[claude claude --resume x]),
      "uv run agent" => launched_via(%w[python3 python3 /venv/bin/agent]) # uv has exec'd the interpreter
    }.each do |command, info|
      time = FakeTime.new
      shell = restoring_shell([foreground, info, info, *Array.new(100) { info }])
      assert_equal :back, waiting_adapter(shell, time).await_agent(h, command: command, grace: 15), command
      assert_equal [0.5, 0.5], time.slept, "#{command}: back on the second poll that shows it"
    end
  end

  def test_await_agent_does_not_take_a_launcher_foreground_seen_only_once
    a = launched_via(%w[node node a.js])
    b = launched_via(%w[uv uv run agent])
    b["result"]["process_info"]["foreground_process_group_id"] = 21
    shell = restoring_shell([foreground, a, foreground, b, foreground, a, b, *Array.new(100) { foreground }])
    h = Wf::Adapter::Handle.new("w1:t1", "w1:p1")
    assert_equal :lost, waiting_adapter(shell).await_agent(h, command: "npx some-agent", grace: 15)
  end

  def test_await_agent_still_loses_a_restored_pane_that_shows_only_its_shell
    time = FakeTime.new
    shell = restoring_shell([foreground, foreground("bash"), foreground("bash"), *Array.new(100) { foreground }])
    h = Wf::Adapter::Handle.new("w1:t1", "w1:p1")
    assert_equal :lost, waiting_adapter(shell, time).await_agent(h, command: "npx some-agent", grace: 15)
    assert_in_delta 15, time.slept.sum, 0.5
  end

  def test_await_agent_loses_a_missing_tab_without_polling
    shell = ScriptedShell.new { |args| args.first(2) == %w[tab get] ? err("tab_not_found") : flunk("polled #{args}") }
    h = Wf::Adapter::Handle.new("w1:t1", "w1:p1")
    assert_equal :lost, waiting_adapter(shell).await_agent(h, command: "claude", grace: 15)
  end

  # daemon 14: at boot herdr lists a restored tab at once but answers
  # pane_not_found for its pane until it has respawned it, about 1.5 s later.
  def test_await_agent_waits_for_a_pane_herdr_has_not_respawned_yet
    shell = restoring_shell([:pane_not_found, :pane_not_found, foreground, foreground("claude")])
    h = Wf::Adapter::Handle.new("w1:t1", "w1:p1")
    assert_equal :back, waiting_adapter(shell).await_agent(h, command: "claude", grace: 15)
  end

  def test_await_agent_loses_a_pane_herdr_still_does_not_have_after_the_grace
    time = FakeTime.new
    shell = restoring_shell([foreground, *Array.new(100) { :pane_not_found }])
    h = Wf::Adapter::Handle.new("w1:t1", "w1:p1")
    assert_equal :lost, waiting_adapter(shell, time).await_agent(h, command: "claude", grace: 15)
    assert_in_delta 15, time.slept.sum, 0.5
  end

  # Review: a command run through a shell (`bash -lc '...'`) is named for
  # the shell, which the pane's own idle login shell matches.
  def idle_login_shell(name = "bash")
    { "result" => { "process_info" => { "foreground_process_group_id" => 10, "shell_pid" => 10,
                                        "foreground_processes" => [{ "name" => name, "argv" => ["-#{name}"],
                                                                     "pid" => 10 }] } } }
  end

  def test_await_agent_does_not_take_the_panes_own_shell_for_an_agent_launched_through_a_shell
    h = Wf::Adapter::Handle.new("w1:t1", "w1:p1")
    { "bash -lc 'claude --resume x'" => "bash", "sh -c \"pi --session s\"" => "sh",
      "env FOO=1 zsh -c claude" => "zsh" }.each do |command, login|
      time = FakeTime.new
      shell = restoring_shell(Array.new(100) { idle_login_shell(login) })
      assert_equal :lost, waiting_adapter(shell, time).await_agent(h, command: command, grace: 15), command
    end
  end

  def test_await_agent_takes_an_agent_launched_through_a_shell_once_it_holds_the_foreground
    h = Wf::Adapter::Handle.new("w1:t1", "w1:p1")
    info = launched_via(%w[bash bash -lc claude], %w[claude claude --resume x])
    shell = restoring_shell([idle_login_shell, info, info, *Array.new(100) { info }])
    assert_equal :back, waiting_adapter(shell).await_agent(h, command: "bash -lc 'claude --resume x'", grace: 15)
  end

  def test_agent_name_is_nil_for_a_shell_or_a_wrapper_flag
    name = ->(c) { Wf::Adapters::Herdr.agent_name(c) }
    assert_nil name.("bash -lc 'claude'")
    assert_nil name.("/bin/sh -c \"pi\"")
    assert_nil name.("env -i claude")
  end

  def test_agent_name_is_the_launched_program
    name = ->(c) { Wf::Adapters::Herdr.agent_name(c) }
    assert_equal "claude", name.("claude --model x")
    assert_equal "pi", name.("env FOO=1 pi --session s")
    assert_equal "pi", name.("exec BAR=2 pi")
    assert_equal "claude", name.("/usr/local/bin/claude")
    assert_equal "claude", name.("claude --append-system-prompt 'a; b | c && d'")
    assert_nil name.("export X=1; claude")
    assert_nil name.("claude && true")
    assert_nil name.("claude || true")
    assert_nil name.("claude | tee log")
    assert_nil name.("FOO=1")
    assert_nil name.("")
  end

  def test_the_base_adapter_answers_from_alive
    a = Class.new(Wf::Adapter) { define_method(:alive?) { |h| h.window_id == "up" } }.new
    assert_equal :back, a.await_agent(Wf::Adapter::Handle.new("up", "p"), command: "x", grace: 1)
    assert_equal :lost, a.await_agent(Wf::Adapter::Handle.new("down", "p"), command: "x", grace: 1)
    assert_equal 15, Wf::Adapter::RESTORE_GRACE
  end

  def test_server_up_asks_herdr_status
    assert waiting_adapter(ScriptedShell.new { status_json }).server_up?
    refute waiting_adapter(ScriptedShell.new { { "server" => { "running" => false } } }).server_up?
    refute waiting_adapter(ScriptedShell.new { err("server_unavailable") }).server_up?
    refute waiting_adapter(ScriptedShell.new { err("server_not_running") }).server_up?
    refute waiting_adapter(ScriptedShell.new { err("invalid_params") }).server_up?
    missing = Wf::Adapters::Herdr.new(env: {}, invocation_dir: Dir.pwd, bin: "/nonexistent/herdr")
    assert_raises(Wf::Adapter::Error) { missing.server_up? }
  end

  # cycle multiplexers 01: the daemon's status line for herdr.
  def test_health_answers_the_status_line
    assert_equal "up", waiting_adapter(ScriptedShell.new { status_json }).health
    assert_equal "unreachable", waiting_adapter(ScriptedShell.new { { "server" => { "running" => false } } }).health
    assert_equal "unreachable", waiting_adapter(ScriptedShell.new { err("server_not_running") }).health
    assert_equal "unreachable", waiting_adapter(ScriptedShell.new { ["not json", "", 0] }).health
    missing = Wf::Adapters::Herdr.new(env: {}, invocation_dir: Dir.pwd, bin: "/nonexistent/herdr")
    assert_equal "not installed", missing.health
  end

  def test_herdr_restores_its_agents_after_a_reboot
    assert_includes adapter(ScriptedShell.new { {} }).capabilities, :restore
  end

  def test_herdr_ignores_a_socket_and_the_handles_run
    a = Wf::Adapters::Herdr.new(env: {}, invocation_dir: Dir.pwd, socket: "work", shell: ScriptedShell.new { ["", "", 0] })
    a.close(Wf::Adapter::Handle.new("w1:t1", "w1:p1", "r-1"))
    assert_equal "up", Class.new(Wf::Adapter).new.health
  end

  # tui-v2 06
  def test_notify_and_focus_run_the_herdr_commands
    shell = ScriptedShell.new { ["", "", 0] }
    a = adapter(shell)
    assert_includes a.capabilities, :notify
    a.notify(title: "wf: r-1 asked", body: "build: Tabs or spaces?")
    assert_nil a.focus(Wf::Adapter::Handle.new("w1:t3", "w1:p3"))
    assert_equal [["notification", "show", "wf: r-1 asked", "--body", "build: Tabs or spaces?", "--sound", "request"],
                  ["tab", "focus", "w1:t3"]], shell.calls
  end

  def test_a_failed_notify_raises_an_adapter_error
    a = adapter(ScriptedShell.new { err("pane_not_found") })
    assert_raises(Wf::Adapter::Error) { a.notify(title: "t", body: "b") }
  end

  # A herdr server shutting down (a clean reboot stops it under a running
  # run), or none answering at its socket, is herdr going away, not a failed
  # command: Adapter::Unavailable, still an Adapter::Error.
  def test_a_server_shutting_down_or_gone_is_unavailable
    h = Wf::Adapter::Handle.new("w1:t1", "w1:p1")
    %w[server_unavailable server_not_running].each do |code|
      a = adapter(ScriptedShell.new { err(code) })
      e = assert_raises(Wf::Adapter::Unavailable) { a.status(h) }
      assert_kind_of Wf::Adapter::Error, e
      assert_equal "herdr went away (herdr agent get: #{code})", e.message
      assert_raises(Wf::Adapter::Unavailable) { a.alive?(h) }
      assert_raises(Wf::Adapter::Unavailable) { a.window_exists?(h) }
      assert_raises(Wf::Adapter::Unavailable) { a.close(h) }
    end
  end

  def test_a_herdr_call_cut_by_a_signal_is_unavailable
    a = adapter(ScriptedShell.new { ["", "", nil] })
    assert_raises(Wf::Adapter::Unavailable) { a.status(Wf::Adapter::Handle.new("w1:t1", "w1:p1")) }
  end

  def test_other_herdr_errors_are_not_unavailable
    a = adapter(ScriptedShell.new { err("invalid_params") })
    e = assert_raises(Wf::Adapter::Error) { a.status(Wf::Adapter::Handle.new("w1:t1", "w1:p1")) }
    refute_kind_of Wf::Adapter::Unavailable, e
  end
end
