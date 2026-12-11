# frozen_string_literal: true

require "test_helper"
require "tmpdir"

# The tmux adapter against a scripted `tmux` CLI (no tmux needed).
class TmuxAdapterTest < Minitest::Test
  include WfTestHelpers

  # Records each call (args, stdin) and answers [out, err, exit].
  class ScriptedShell
    attr_reader :calls, :stdins, :envs

    def initialize(&responder)
      @responder = responder
      @calls = []
      @stdins = []
      @envs = []
    end

    def call(*args, stdin: nil, env: Wf::Adapters::Tmux::Shell::UNSET)
      @calls << args
      @stdins << stdin
      @envs << env
      @responder.call(args) || ["", "", 0]
    end

    def cmds = calls.map { |c| c.first == "-L" ? c[2] : c.first }
  end

  def fail_with(text) = ["", "#{text}\n", 1]

  def adapter(shell, socket: nil, tpgid: ->(_pid) { 100 }, env: { "WF_PROJECT" => "acme/storefront" }, clock: nil,
              host: false)
    clock ||= Wf::FakeClock.new
    Wf::Adapters::Tmux.new(env: env, invocation_dir: Dir.pwd, socket: socket, shell: shell, tpgid: tpgid,
                           sleep: ->(s) { clock.sleep(s) }, now: -> { clock.now.to_f }, host: host)
  end

  def test_capabilities_name_bind_and_health
    shell = ScriptedShell.new { ["tmux 3.7b\n", "", 0] }
    a = adapter(shell)
    assert_equal %i[group notify], a.capabilities
    assert_equal "tmux", a.name
    assert a.group_each_run?
    assert_equal [], a.bind!
    assert_equal "installed (3.7b)", a.health
    assert_equal [["-V"], ["-V"]], shell.calls

    missing = ScriptedShell.new { raise Wf::Adapter::Missing, "tmux: tmux not found on PATH" }
    assert_equal "not installed", adapter(missing).health
    assert_raises(Wf::Adapter::Missing) { adapter(missing).bind! }
  end

  def test_a_socket_adds_dash_l_to_every_call
    shell = ScriptedShell.new { ["tmux 3.7b\n", "", 0] }
    adapter(shell, socket: "work").bind!
    assert_equal [["-L", "work", "-V"]], shell.calls
  end

  def test_the_real_shell_runs_tmux_without_the_callers_tmux_variables
    with_tmp do |dir|
      bin = File.join(dir, "tmux")
      File.write(bin, "#!/bin/sh\necho \"TMUX=${TMUX-unset} PANE=${TMUX_PANE-unset} $*\"; cat\n")
      File.chmod(0o755, bin)
      saved = ENV.values_at("TMUX", "TMUX_PANE")
      ENV["TMUX"] = "/tmp/tmux-1/default,1,0"
      ENV["TMUX_PANE"] = "%1"
      out, _err, code = Wf::Adapters::Tmux::Shell.new(bin).call("-L", "x", "load-buffer", stdin: "text")
      assert_equal 0, code
      assert_equal "TMUX=unset PANE=unset -L x load-buffer\ntext", out
    ensure
      ENV["TMUX"], ENV["TMUX_PANE"] = saved
    end
    e = assert_raises(Wf::Adapter::Missing) { Wf::Adapters::Tmux::Shell.new("/nonexistent/tmux").call("-V") }
    assert_equal "tmux: /nonexistent/tmux not found on PATH", e.message
  end

  # A server keeps the environment of whoever started it, for every window
  # opened there later: one a daemon's child starts must not tell the owner's
  # wf run there that it is the daemon's child (cycle detach).
  def test_a_server_the_daemons_child_starts_learns_nothing_of_the_daemon
    with_tmp do |dir|
      bin = File.join(dir, "tmux")
      File.write(bin, "#!/bin/sh\necho \"CHILD=${WF_DAEMON_CHILD-unset} RUN=${WF_DAEMON_RUN-unset}\"\n")
      File.chmod(0o755, bin)
      ENV["WF_DAEMON_CHILD"] = "1"
      ENV["WF_DAEMON_RUN"] = "r-1"
      [{}, { env: INSIDE }].each do |opts|
        assert_equal "CHILD=unset RUN=unset\n", Wf::Adapters::Tmux::Shell.new(bin).call("-V", **opts).first
      end
    ensure
      ENV.delete("WF_DAEMON_CHILD")
      ENV.delete("WF_DAEMON_RUN")
    end
  end

  # Nor which project's state the run's is, which the daemon told the child; a
  # terminal's run is the owner's, who may have set it there.
  def test_only_a_server_the_daemons_child_starts_is_not_told_wf_state_dir
    with_tmp do |dir|
      bin = File.join(dir, "tmux")
      File.write(bin, "#!/bin/sh\necho \"tmux ${WF_STATE_DIR-unset}\"\n")
      File.chmod(0o755, bin)
      ENV["WF_STATE_DIR"] = "/p/.wf"
      { { Wf::Daemon::CHILD_MARK => "1" } => "unset", {} => "/p/.wf" }.each do |env, told|
        tmux = Wf::Adapters::Tmux.new(env: env.merge("WF_STATE_DIR" => "/p/.wf"), invocation_dir: dir, bin: bin)
        assert_equal "installed (#{told})", tmux.health
      end
    ensure
      ENV.delete("WF_STATE_DIR")
    end
  end

  # A daemon from before the mark gives it only by being the parent.
  def test_a_server_the_child_of_an_older_wfs_daemon_starts_is_not_told_wf_state_dir
    with_tmp do |dir|
      bin = File.join(dir, "tmux")
      File.write(bin, "#!/bin/sh\necho \"tmux ${WF_STATE_DIR-unset}\"\n")
      File.chmod(0o755, bin)
      env = { "WF_STATE_DIR" => "/p/.wf", "XDG_STATE_HOME" => dir }
      lock = Wf::Daemon::Paths.new(env).lock
      FileUtils.mkdir_p(File.dirname(lock))
      File.write(lock, "#{Process.ppid}\n")
      ENV["WF_STATE_DIR"] = "/p/.wf"
      File.open(lock) do |f|
        f.flock(File::LOCK_EX)
        assert_equal "installed (unset)", Wf::Adapters::Tmux.new(env: env, invocation_dir: dir, bin: bin).health
      end
    ensure
      ENV.delete("WF_STATE_DIR")
    end
  end

  def test_a_failed_command_raises_command_error_with_status_and_stderr
    a = adapter(ScriptedShell.new { ["", "unknown command: nope\n", 1] })
    e = assert_raises(Wf::Adapters::Tmux::CommandError) { a.bind! }
    assert_equal 1, e.status
    assert_equal "unknown command: nope", e.stderr
    assert_equal "tmux -V: unknown command: nope", e.message
  end

  # first: what the initial window @7 says it is (tag|mark).
  def session_shell(dir, first_path: dir, first: "|r-1")
    ScriptedShell.new do |args|
      case args.first
      when "new-session" then ["$4 @7 %9 #{first_path}\n", "", 0]
      when "new-window" then ["$4 @8 %10 #{dir}\n", "", 0]
      when "list-panes" then ["#{first}\n", "", 0] if args[2] == "@7"
      end
    end
  end

  def test_group_opens_a_session_named_for_the_project_and_run
    with_tmp do |dir|
      shell = session_shell(dir)
      assert_equal "$4", adapter(shell).group(path: dir, repo: nil, label: "r-c41a")
      assert_equal ["new-session", "-d", "-s", "wf-acme_storefront-r-c41a", "-c", dir, "-x", "200", "-y", "50",
                    "-P", "-F", "\#{session_id} \#{window_id} \#{pane_id} \#{pane_current_path}"], shell.calls.first
      assert_equal %w[set-option -w -t @7 @wf_first r-c41a], shell.calls.last, "marked as the session's initial window"
    end
  end

  def test_group_without_wf_project_names_the_session_for_the_invocation_dir
    with_tmp do |dir|
      shell = session_shell(dir)
      a = Wf::Adapters::Tmux.new(env: {}, invocation_dir: File.join(dir, "my.app"), shell: shell)
      a.group(path: dir, repo: nil, label: "r-1")
      assert_equal "wf-my_app-r-1", shell.calls.first[3]
    end
  end

  def test_group_refuses_a_duplicate_session
    shell = ScriptedShell.new { fail_with("duplicate session: wf-acme_storefront-r-1") }
    e = assert_raises(Wf::Adapter::Error) { adapter(shell).group(path: Dir.pwd, repo: nil, label: "r-1") }
    assert_match(/a tmux session named wf-acme_storefront-r-1 already exists/, e.message)
  end

  def test_group_refuses_a_session_opened_elsewhere
    with_tmp do |dir|
      shell = session_shell(dir, first_path: "/")
      e = assert_raises(Wf::Adapter::Error) { adapter(shell).group(path: dir, repo: nil, label: "r-1") }
      assert_equal "tmux: opened the session in / instead of #{dir}; the agent was not started", e.message
      assert_equal %w[kill-session -t $4], shell.calls.last
    end
  end

  ENV1 = { "WF_RUN" => "r-1", "WF_ROLE" => "dev", "WF_DAEMON_RUN" => nil, "PATH" => "/wf/exe:/usr/bin" }.freeze

  NEW_WINDOW_F = ["-P", "-F", "\#{session_id} \#{window_id} \#{pane_id} \#{pane_current_path}"].freeze

  # Agent env 04a: the first agent opens a window with -e as later ones do,
  # and only then is the session's initial window killed, so the session
  # never runs out of windows.
  def test_every_launch_opens_a_window_and_the_first_then_kills_the_sessions_initial_window
    with_tmp do |dir|
      shell = session_shell(dir)
      a = adapter(shell)
      group = a.group(path: dir, repo: nil, label: "r-1")

      h = a.launch(command: "claude", env: ENV1, cwd: dir, label: "r-1/dev", group: group)
      assert_equal ["@8", "%10", "r-1"], h.to_a
      assert_equal [["new-window", "-d", "-t", "$4:", "-n", "r-1/dev", "-c", dir, "-e", "WF_RUN=r-1",
                     "-e", "WF_ROLE=dev", "-e", "WF_DAEMON_RUN=", *NEW_WINDOW_F],
                    %w[set-option -w -t @8 @wf_run r-1],
                    ["send-keys", "-t", "%10", "-l", "export PATH='/wf/exe:/usr/bin'; claude"],
                    %w[send-keys -t %10 Enter],
                    ["list-panes", "-t", "@7", "-F", Wf::Adapters::Tmux::FIRST],
                    %w[kill-window -t @7]], shell.calls[2..]

      shell.calls.clear
      h = a.launch(command: "pi", env: ENV1.merge("WF_ROLE" => "rev"), cwd: dir, label: "r-1/rev", group: group)
      assert_equal ["@8", "%10", "r-1"], h.to_a
      assert_equal [["new-window", "-d", "-t", "$4:", "-n", "r-1/rev", "-c", dir, "-e", "WF_RUN=r-1",
                     "-e", "WF_ROLE=rev", "-e", "WF_DAEMON_RUN=", *NEW_WINDOW_F],
                    %w[set-option -w -t @8 @wf_run r-1],
                    ["send-keys", "-t", "%10", "-l", "export PATH='/wf/exe:/usr/bin'; pi"],
                    %w[send-keys -t %10 Enter]], shell.calls
    end
  end

  # Agent env 04a: a whitelisted value goes to every window with -e, as is,
  # and is never typed, so it lands in no shell history or scrollback.
  def test_a_whitelisted_value_is_passed_with_e_and_never_typed
    with_tmp do |dir|
      shell = session_shell(dir)
      a = adapter(shell)
      group = a.group(path: dir, repo: nil, label: "r-1")
      env = { "CLAUDE_CONFIG_DIR" => "/a b/it's $HOME", "API_TOKEN" => "s3cret", "WF_RUN" => "r-1" }
      a.launch(command: "claude", env: env, cwd: dir, label: "r-1/dev", group: group)
      a.launch(command: "pi", env: env, cwd: dir, label: "r-1/rev", group: group)
      new_windows = shell.calls.select { |c| c.first == "new-window" }
      assert_equal 2, new_windows.size
      new_windows.each do |c|
        assert_includes c, "CLAUDE_CONFIG_DIR=/a b/it's $HOME"
        assert_includes c, "API_TOKEN=s3cret"
      end
      typed = shell.calls.select { |c| c.first == "send-keys" }.flatten.join("\n")
      refute_match(/s3cret|it's|CLAUDE_CONFIG_DIR|API_TOKEN/, typed)
    end
  end

  # A window that opens elsewhere is refused and closed. For the first, the
  # initial window stays (the session would end with it) for the next try.
  def test_a_refused_first_window_leaves_the_sessions_initial_window
    with_tmp do |dir|
      paths = ["/", dir]
      shell = ScriptedShell.new do |args|
        case args.first
        when "new-session" then ["$4 @7 %9 #{dir}\n", "", 0]
        when "new-window" then ["$4 @8 %10 #{paths.shift}\n", "", 0]
        when "list-panes" then ["|r-1\n", "", 0]
        end
      end
      a = adapter(shell)
      group = a.group(path: dir, repo: nil, label: "r-1")
      e = assert_raises(Wf::Adapter::Error) do
        a.launch(command: "claude", env: ENV1, cwd: dir, label: "r-1/dev", group: group)
      end
      assert_equal "tmux: opened the window in / instead of #{dir}; the agent was not started", e.message
      assert_equal [%w[new-window kill-window], %w[kill-window -t @8]], [shell.cmds.last(2), shell.calls.last]
      refute_includes shell.calls, %w[kill-window -t @7]
      a.launch(command: "claude", env: ENV1, cwd: dir, label: "r-1/dev", group: group)
      assert_equal %w[kill-window -t @7], shell.calls.last
    end
  end

  # The initial window is killed only while it is still the run's untouched
  # one: ids restart with the server, and a tagged window is an agent's.
  def test_an_initial_window_that_is_no_longer_the_runs_is_left_alone
    with_tmp do |dir|
      ["r-1|r-1", "|r-2", "", nil].each do |first|
        shell = first ? session_shell(dir, first: first) : ScriptedShell.new do |args|
          case args.first
          when "new-session" then ["$4 @7 %9 #{dir}\n", "", 0]
          when "new-window" then ["$4 @8 %10 #{dir}\n", "", 0]
          when "list-panes" then fail_with("can't find window: @7")
          end
        end
        a = adapter(shell)
        group = a.group(path: dir, repo: nil, label: "r-1")
        a.launch(command: "claude", env: ENV1, cwd: dir, label: "r-1/dev", group: group)
        refute_includes shell.cmds, "kill-window", first.inspect
      end
    end
  end

  def test_a_launch_needs_the_runs_session
    e = assert_raises(Wf::Adapter::Error) do
      adapter(ScriptedShell.new).launch(command: "claude", env: ENV1, cwd: Dir.pwd, label: "r-1/dev")
    end
    assert_match(/no session/, e.message)
  end

  # On a busy machine tmux can answer before the pane's shell has its
  # terminal, and prints no path: the adapter asks again. paths: what each
  # later read answers, the last one from then on; a Proc is called.
  def slow_shell(*paths, server: {})
    ScriptedShell.new do |args|
      case args.first
      when "new-session" then ["$4 @7 %9 \n", "", 0]
      when "new-window" then ["$4 @8 %10 \n", "", 0]
      when "display-message" then ["$4\n", "", 0]
      when "list-panes"
        path = paths.size > 1 ? paths.shift : paths.first
        path = path.call if path.is_a?(Proc)
        path.is_a?(Array) ? path : ["%1|/other\n#{args[2]}|#{path}\n", "", 0]
      when *server.keys then server[args.first]
      end
    end
  end

  def open_session(shell, dir, clock: nil)
    adapter(shell, clock: clock).group(path: dir, repo: nil, label: "r-1")
  end

  def open_window(shell, dir, clock: nil)
    adapter(shell, clock: clock, env: INSIDE, host: true).launch(command: "wf", env: {}, cwd: dir, label: "wf run fix")
  end

  OPENERS = { open_session: ["session", %w[kill-session -t $4], "%9"],
              open_window: ["window", %w[kill-window -t @8], "%10"] }.freeze

  def test_a_path_tmux_does_not_know_yet_is_read_again
    with_tmp do |dir|
      OPENERS.each do |opener, (_, kill, pane)|
        clock = Wf::FakeClock.new
        start = clock.now
        shell = slow_shell("", "", dir)
        send(opener, shell, dir, clock: clock)
        assert_equal [["list-panes", "-t", pane, "-F", "\#{pane_id}|\#{pane_current_path}"]] * 3,
                     shell.calls.select { |c| c.first == "list-panes" }
        assert_in_delta 2 * Wf::Adapters::Tmux::POLL, clock.now - start, 0.001
        refute_includes shell.calls, kill
      end
    end
  end

  def test_a_wrong_path_is_refused_at_once_even_when_it_was_empty_first
    with_tmp do |dir|
      OPENERS.each do |opener, (word, kill, _)|
        shell = slow_shell("", "/", dir)
        e = assert_raises(Wf::Adapter::Error) { send(opener, shell, dir) }
        assert_equal "tmux: opened the #{word} in / instead of #{dir}; the agent was not started", e.message
        assert_equal kill, shell.calls.last
        refute_includes shell.cmds, "send-keys"
      end
    end
  end

  def test_a_path_that_stays_empty_is_refused_after_a_short_wait
    with_tmp do |dir|
      OPENERS.each do |opener, (word, kill, _)|
        clock = Wf::FakeClock.new
        start = clock.now
        shell = slow_shell("")
        e = assert_raises(Wf::Adapter::Error) { send(opener, shell, dir, clock: clock) }
        assert_equal "tmux: opened the #{word} in  instead of #{dir}; the agent was not started", e.message
        assert_in_delta Wf::Adapters::Tmux::PATH_WAIT, clock.now - start, Wf::Adapters::Tmux::POLL
        assert_equal kill, shell.calls.last
        refute_includes shell.cmds, "send-keys"
      end
    end
  end

  # The pane's shell died meanwhile: nothing to wait for, or to close.
  def test_a_pane_gone_before_its_path_is_known_is_refused_at_once
    with_tmp do |dir|
      OPENERS.each do |opener, (word, kill, pane)|
        clock = Wf::FakeClock.new
        start = clock.now
        shell = slow_shell(fail_with("can't find pane: #{pane}"),
                           server: { kill.first => fail_with("can't find #{word}: #{kill.last}") })
        e = assert_raises(Wf::Adapter::Error) { send(opener, shell, dir, clock: clock) }
        assert_equal "tmux: opened the #{word} in  instead of #{dir}; the agent was not started", e.message
        assert_equal start, clock.now
      end
    end
  end

  # Ctrl-C, or tmux failing, while it asks again.
  def test_a_read_cut_short_leaves_no_session_or_window
    with_tmp do |dir|
      OPENERS.each do |opener, (_, kill, _)|
        [-> { raise Interrupt }, fail_with("server busy")].each do |cut|
          shell = slow_shell("", cut)
          error = assert_raises(Interrupt, Wf::Adapters::Tmux::CommandError) { send(opener, shell, dir) }
          refute_match(/instead of/, error.message)
          assert_equal kill, shell.calls.last
        end
      end
    end
  end

  # list-panes answers "<tag>|<pane_pid>|<command>"; tpgid is the tty's
  # foreground group.
  def pane_shell(tag: "r-1", missing: false, paste_fails: false)
    ScriptedShell.new do |args|
      case args.first
      when "list-panes" then missing ? fail_with("can't find pane: %9") : ["#{tag}|100|claude\n", "", 0]
      when "paste-buffer" then fail_with("can't find pane: %9") if paste_fails
      when "delete-buffer" then fail_with("unknown buffer: x")
      end
    end
  end

  H = Wf::Adapter::Handle.new("@7", "%9", "r-1")

  def test_send_text_waits_for_the_agent_settles_once_and_pastes_a_unique_buffer
    clock = Wf::FakeClock.new
    pgid = [100, 100, 200]
    shell = pane_shell
    a = adapter(shell, clock: clock, tpgid: ->(_) { pgid.size > 1 ? pgid.shift : pgid.first })
    t0 = clock.now
    a.send_text(H, "line one\nline two\n\n")
    assert_operator clock.now - t0, :>=, Wf::Adapters::Tmux::SETTLE
    bufs = shell.calls.select { |c| c.first == "load-buffer" }.map { |c| c[2] }
    assert_equal ["load-buffer", "-b", bufs[0], "-"], shell.calls.find { |c| c.first == "load-buffer" }
    assert_equal "line one\nline two", shell.stdins[shell.calls.index { |c| c.first == "load-buffer" }]
    assert_equal [["paste-buffer", "-p", "-d", "-b", bufs[0], "-t", "%9"], %w[send-keys -t %9 Enter],
                  ["delete-buffer", "-b", bufs[0]]], shell.calls.last(3)

    t1 = clock.now
    a.send_text(H, "again")
    assert_equal t1, clock.now, "settles only before the first prompt"
    bufs = shell.calls.select { |c| c.first == "load-buffer" }.map { |c| c[2] }
    assert_equal 2, bufs.uniq.size
  end

  def test_send_text_deletes_the_buffer_when_the_paste_fails
    shell = pane_shell(paste_fails: true)
    a = adapter(shell, tpgid: ->(_) { 200 })
    assert_raises(Wf::Adapters::Tmux::CommandError) { a.send_text(H, "hi") }
    assert_equal "delete-buffer", shell.calls.last.first
    refute_includes shell.cmds, "send-keys"
  end

  def test_send_text_gives_up_at_the_start_timeout_without_pasting
    shell = pane_shell
    a = adapter(shell, tpgid: ->(_) { 100 })
    e = assert_raises(Wf::Adapter::Error) { a.send_text(H, "hi") }
    assert_match(/did not start within 60s; the prompt was not sent/, e.message)
    refute_includes shell.cmds, "load-buffer"
  end

  def test_send_text_to_a_missing_pane_is_refused
    a = adapter(pane_shell(missing: true), tpgid: ->(_) { 200 })
    assert_match(/is gone/, assert_raises(Wf::Adapter::Error) { a.send_text(H, "hi") }.message)
  end

  def test_alive
    a = adapter(pane_shell, tpgid: ->(_) { 100 })
    assert a.alive?(H), "a shell at its prompt before the agent was seen counts as alive"
    a = adapter(pane_shell, tpgid: ->(_) { 200 })
    assert a.alive?(H), "the agent holds the foreground"
    pgid = [200, 100]
    a = adapter(pane_shell, tpgid: ->(_) { pgid.shift })
    assert a.alive?(H)
    refute a.alive?(H), "back at the shell after the agent was seen"
    refute adapter(pane_shell(missing: true)).alive?(H)
    refute adapter(pane_shell(tag: "r-other"), tpgid: ->(_) { 200 }).alive?(H), "someone else's window"
    shell = pane_shell
    adapter(shell).alive?(H)
    assert_equal ["list-panes", "-t", "%9", "-F", Wf::Adapters::Tmux::PANE],
                 shell.calls.first
  end

  def test_close_kills_only_its_own_window
    shell = pane_shell(tag: "r-other")
    adapter(shell).close(H)
    refute_includes shell.cmds, "kill-window"

    shell = pane_shell
    adapter(shell).close(H)
    assert_equal %w[kill-window -t @7], shell.calls.last

    adapter(pane_shell(missing: true)).close(H)
    gone = ScriptedShell.new { |args| fail_with("can't find window: @7") if args.first == "kill-window" }
    adapter(gone).close(Wf::Adapter::Handle.new("@7", "%9"))
  end

  def test_window_exists
    refute adapter(pane_shell(missing: true)).window_exists?(H)
    refute adapter(pane_shell(tag: "r-other")).window_exists?(H)
    shell = pane_shell
    assert adapter(shell).window_exists?(H)
    assert_equal ["list-panes", "-t", "@7", "-F", Wf::Adapters::Tmux::PANE],
                 shell.calls.last
    assert adapter(pane_shell(tag: "")).window_exists?(Wf::Adapter::Handle.new("@7", "%9"))
    refute adapter(ScriptedShell.new { fail_with("no server running on /tmp/tmux-1/x") }).window_exists?(H)
  end

  # Slice 07: a resumed run takes over its agent's window, or reopens it.

  # list-panes answers "<tag>|100|<command>"; the window target answers
  # missing for a missing window.
  def resume_shell(command: "claude", tag: "r-1", missing: nil)
    ScriptedShell.new do |args|
      next unless args.first == "list-panes"

      missing ? fail_with(missing) : ["#{tag}|100|#{command}\n", "", 0]
    end
  end

  def test_await_agent_is_back_at_once_when_the_launched_program_holds_the_foreground
    clock = Wf::FakeClock.new
    shell = resume_shell
    a = adapter(shell, clock: clock, tpgid: ->(_) { 200 })
    t0 = clock.now
    assert_equal :back, a.await_agent(H, command: "claude --resume", grace: 15)
    assert_equal t0, clock.now
    assert_equal [["list-panes", "-t", "@7", "-F", Wf::Adapters::Tmux::PANE],
                  ["list-panes", "-t", "%9", "-F", Wf::Adapters::Tmux::PANE]], shell.calls
  end

  def test_await_agent_is_back_when_a_launcher_holds_the_same_group_on_two_polls
    clock = Wf::FakeClock.new
    t0 = clock.now
    a = adapter(resume_shell(command: "sh"), clock: clock, tpgid: ->(_) { 200 })
    assert_equal :back, a.await_agent(H, command: "/path/to/agent.sh", grace: 15)
    assert_operator clock.now - t0, :<, 1
    pgids = [200, 300, 300]
    a = adapter(resume_shell(command: "sh"), tpgid: ->(_) { pgids.shift })
    assert_equal :back, a.await_agent(H, command: "/path/to/agent.sh", grace: 15)
    assert_empty pgids, "a group that changed is not yet held"
  end

  def test_await_agent_is_lost_at_once_without_its_window
    ["can't find window: @7", "no server running on /tmp/tmux-1/wf", "error connecting to /tmp/tmux-1/wf (No such file or directory)"].each do |err|
      clock = Wf::FakeClock.new
      shell = resume_shell(missing: err)
      t0 = clock.now
      assert_equal :lost, adapter(shell, clock: clock, tpgid: ->(_) { 200 }).await_agent(H, command: "claude", grace: 15), err
      assert_equal t0, clock.now
      assert_equal 1, shell.calls.size
    end
    clock = Wf::FakeClock.new
    t0 = clock.now
    a = adapter(resume_shell(tag: "r-other"), clock: clock, tpgid: ->(_) { 200 })
    assert_equal :lost, a.await_agent(H, command: "claude", grace: 15), "ids are reused after a server restart"
    assert_equal t0, clock.now
  end

  def test_await_agent_is_lost_after_the_grace_with_the_shell_in_the_foreground
    clock = Wf::FakeClock.new
    t0 = clock.now
    a = adapter(resume_shell(command: "bash"), clock: clock, tpgid: ->(_) { 100 })
    assert_equal :lost, a.await_agent(H, command: "claude", grace: 15)
    assert_operator clock.now - t0, :>=, 15
  end

  def test_an_adopted_window_with_the_shell_in_the_foreground_is_not_alive
    a = adapter(resume_shell(command: "bash"), tpgid: ->(_) { 100 })
    a.adopt(H)
    refute a.alive?(H)
    pgid = [200, 100]
    a = adapter(resume_shell, tpgid: ->(_) { pgid.shift })
    a.adopt(H)
    assert a.alive?(H)
    refute a.alive?(H)
  end

  # list-windows -t <session> answers the session's name with each window
  # in it (windows: each one's tag and initial-window mark); new-session
  # opens $5 and new-window opens @8 %10 in it; list-panes answers a
  # window's tag and mark, the new session's @9 as its initial window.
  def reopen_shell(dir, name: nil, windows: ["r-1|r-1"])
    ScriptedShell.new do |args|
      case args.first
      when "list-windows"
        next fail_with("can't find session: $4") unless name

        [windows.each_with_index.map { |w, i| "#{name}|#{w}|@#{7 + i}|%#{9 + i}\n" }.join, "", 0]
      when "list-panes"
        i = args[2].delete("@").to_i - 7
        ["#{args[2] == "@9" && !name ? "|r-1" : windows[i]}\n", "", 0]
      when "new-session" then ["$5 @9 %11 #{dir}\n", "", 0]
      when "new-window" then ["#{args[3].chomp(":")} @8 %10 #{dir}\n", "", 0]
      end
    end
  end

  def test_a_launch_into_the_runs_recorded_session_opens_a_window_there
    with_tmp do |dir|
      shell = reopen_shell(dir, name: "wf-acme_storefront-r-1")
      a = adapter(shell)
      h = a.launch(command: "pi", env: ENV1, cwd: dir, label: "r-1/rev", group: "$4")
      assert_equal ["@8", "%10", "r-1"], h.to_a
      assert_equal ["list-windows", "-t", "$4", "-F", "\#{session_name}|\#{@wf_run}|\#{@wf_first}|\#{window_id}|\#{pane_id}"],
                   shell.calls.first
      assert_equal %w[list-windows new-window set-option send-keys send-keys], shell.cmds
      assert_equal "$4:", shell.calls[1][3]
      a.launch(command: "pi", env: ENV1, cwd: dir, label: "r-1/qa", group: "$4")
      assert_equal 1, shell.cmds.count("list-windows"), "checked once per process"
    end
  end

  # A run detached (or resumed) before its first agent: the session's initial
  # window still waits, and the first launch kills it once the agent's window
  # is open, so no stray shell window is left (D21, Agent env 04a).
  def test_the_first_launch_after_a_handover_kills_the_sessions_initial_window
    with_tmp do |dir|
      shell = reopen_shell(dir, name: "wf-acme_storefront-r-1", windows: ["|", "|", "|r-1"])
      a = adapter(shell)
      h = a.launch(command: "claude", env: ENV1, cwd: dir, label: "r-1/dev", group: "$4")
      assert_equal ["@8", "%10", "r-1"], h.to_a
      assert_equal %w[list-windows new-window set-option send-keys send-keys list-panes kill-window], shell.cmds
      assert_equal %w[kill-window -t @9], shell.calls.last, "the marked window, not the owner's"
      shell.calls.clear
      a.launch(command: "pi", env: ENV1, cwd: dir, label: "r-1/rev", group: "$4")
      assert_equal %w[new-window set-option send-keys send-keys], shell.cmds
    end
  end

  # The session is named for $WF_PROJECT when its runner had it; the daemon's
  # child, which takes the run over, has not.
  def test_the_runs_session_is_its_own_whatever_project_named_it
    with_tmp do |dir|
      shell = reopen_shell(dir, name: "wf-acme_storefront-r-1")
      adapter(shell, env: {}).launch(command: "pi", env: ENV1, cwd: dir, label: "r-1/rev", group: "$4")
      assert_equal %w[list-windows new-window set-option send-keys send-keys], shell.cmds
    end
  end

  def test_a_launch_into_a_session_that_is_gone_reopens_it_under_the_same_name
    with_tmp do |dir|
      shell = reopen_shell(dir)
      a = adapter(shell)
      h = a.launch(command: "claude", env: ENV1, cwd: dir, label: "r-1/dev", group: "$4")
      assert_equal ["@8", "%10", "r-1"], h.to_a
      assert_equal "wf-acme_storefront-r-1", shell.calls.find { |c| c.first == "new-session" }[3]
      assert_equal %w[list-windows new-session set-option new-window set-option send-keys send-keys list-panes
                      kill-window], shell.cmds
      assert_equal ["$5:", %w[kill-window -t @9]], [shell.calls[3][3], shell.calls.last]

      shell.calls.clear
      h = a.launch(command: "pi", env: ENV1, cwd: dir, label: "r-1/rev", group: "$4")
      assert_equal "$5:", shell.calls.first[3], "later launches land in the new session"
      assert_equal %w[new-window set-option send-keys send-keys], shell.cmds
    end
  end

  def test_a_recorded_session_id_now_naming_another_session_counts_as_gone
    with_tmp do |dir|
      shell = reopen_shell(dir, name: "main")
      adapter(shell).launch(command: "claude", env: ENV1, cwd: dir, label: "r-1/dev", group: "$4")
      assert_equal %w[list-windows new-session], shell.cmds.first(2)
    end
  end

  # What the other slices build from the registry gets this adapter.

  def with_path(dir)
    saved = ENV.fetch("PATH", nil)
    ENV["PATH"] = dir
    yield
  ensure
    ENV["PATH"] = saved
  end

  def test_the_daemons_tmux_line_is_the_adapters_health
    with_tmp do |dir|
      with_path(dir) { assert_equal "not installed", Wf::Daemon.default_health(:tmux).call({}) }
      File.write(File.join(dir, "tmux"), "#!/bin/sh\necho 'tmux 9.9z'\n")
      File.chmod(0o755, File.join(dir, "tmux"))
      with_path(dir) { assert_equal "installed (9.9z)", Wf::Daemon.default_health(:tmux).call({}) }
    end
  end

  def test_the_tuis_rejection_names_tmux_when_it_is_not_installed
    a = Wf::Adapters::Tmux.new(env: {}, invocation_dir: Dir.pwd, bin: "/nonexistent/tmux")
    r = Wf::Tui::StartRun.call(workflow: "fix", request: "do it", cwd: "/repo", env: {}, adapter: a, bin: "/w")
    assert_equal "tmux is not installed; start it in a shell:\ncd '/repo' && '/w/wf' run 'fix' 'do it'\n" \
                 "(tmux: /nonexistent/tmux not found on PATH)", r.message
  end

  def test_clean_and_g_build_tmux_on_the_runs_recorded_socket
    resolver = Wf::CLI.new(env: {}, cwd: Dir.pwd).send(:mux_resolver)
    a = resolver.call({ kind: :tmux, socket: "work" })
    assert_instance_of Wf::Adapters::Tmux, a
    assert_equal "work", a.instance_variable_get(:@socket)
    assert_same a, resolver.call({ kind: :tmux, socket: "work" })
    assert_nil resolver.call({ kind: :tmux, socket: nil }).instance_variable_get(:@socket)
  end

  def test_recovery_does_not_wait_for_tmux
    refute_includes Wf::Muxes.build(:tmux, env: {}, invocation_dir: Dir.pwd).capabilities, :restore
  end

  # Cycle multiplexers 08: notify and focus, for the TUI inside tmux.

  INSIDE = { "TMUX" => "/tmp/tmux-1000/default,4242,0", "TMUX_PANE" => "%3" }.freeze

  def test_the_real_shell_keeps_the_tmux_variables_it_is_given
    with_tmp do |dir|
      bin = File.join(dir, "tmux")
      File.write(bin, "#!/bin/sh\necho \"TMUX=${TMUX-unset} PANE=${TMUX_PANE-unset} $*\"\n")
      File.chmod(0o755, bin)
      out, = Wf::Adapters::Tmux::Shell.new(bin).call("list-clients", env: INSIDE)
      assert_equal "TMUX=/tmp/tmux-1000/default,4242,0 PANE=%3 list-clients\n", out
    end
  end

  def test_the_host_talks_to_the_tuis_own_server_with_its_tmux_variables
    shell = ScriptedShell.new { ["tmux 3.7b\n", "", 0] }
    adapter(shell, socket: "ignored", env: INSIDE, host: true).bind!
    assert_equal [["-V"]], shell.calls
    assert_equal [INSIDE], shell.envs
  end

  def test_notify_shows_one_message_on_every_attached_client
    shell = ScriptedShell.new { |args| ["/dev/pts/1\n/dev/pts/7\n", "", 0] if args.first == "list-clients" }
    adapter(shell, env: INSIDE, host: true).notify(title: "wf: r-1 asked", body: "build: 100# done?\nmore")
    assert_equal [["list-clients", "-F", '#{client_tty}'],
                  ["display-message", "-c", "/dev/pts/1", "-d", "5000", "wf: r-1 asked: build: 100## done? more"],
                  ["display-message", "-c", "/dev/pts/7", "-d", "5000", "wf: r-1 asked: build: 100## done? more"]],
                 shell.calls
    assert_equal [INSIDE] * 3, shell.envs
  end

  def test_notify_with_no_client_attached_shows_nothing_and_says_nothing
    shell = ScriptedShell.new { ["", "", 0] }
    assert_nil adapter(shell, env: INSIDE, host: true).notify(title: "t", body: "b")
    assert_equal ["list-clients"], shell.cmds
  end

  def focus_shell(socket_path)
    ScriptedShell.new { |args| ["#{socket_path}\n", "", 0] if args.include?("display-message") }
  end

  def test_focus_on_the_tuis_own_server_switches_its_client_to_the_window
    shell = focus_shell("/tmp/tmux-1000/default")
    assert_nil adapter(shell, env: INSIDE).focus(Wf::Adapter::Handle.new("@5", "%9", "r-1"))
    assert_equal [["display-message", "-p", '#{socket_path}'], ["switch-client", "-t", "@5"]], shell.calls
    assert_equal [Wf::Adapters::Tmux::Shell::UNSET, INSIDE], shell.envs
  end

  def test_focus_on_a_recorded_socket_the_tui_sits_in_switches_on_it
    shell = focus_shell("/tmp/tmux-1000/work")
    env = INSIDE.merge("TMUX" => "/tmp/tmux-1000/work,77,1")
    assert_nil adapter(shell, socket: "work", env: env).focus(Wf::Adapter::Handle.new("@5", "%9", "r-1"))
    assert_equal [["-L", "work", "display-message", "-p", '#{socket_path}'], ["-L", "work", "switch-client", "-t", "@5"]],
                 shell.calls
  end

  def test_focus_on_another_server_answers_the_attach_command_and_switches_nothing
    shell = focus_shell("/tmp/tmux-1000/work")
    assert_equal "tmux -L work attach -t @5",
                 adapter(shell, socket: "work", env: INSIDE).focus(Wf::Adapter::Handle.new("@5", "%9", "r-1"))
    assert_equal ["display-message"], shell.cmds
    assert_equal 'tmux -L my\\ work attach -t @5',
                 adapter(focus_shell("x"), socket: "my work", env: INSIDE).focus(Wf::Adapter::Handle.new("@5", nil, "r-1"))
  end

  def test_focus_outside_tmux_answers_the_attach_command_and_runs_nothing
    shell = ScriptedShell.new { flunk "ran tmux" }
    assert_equal "tmux attach -t @5", adapter(shell, env: {}).focus(Wf::Adapter::Handle.new("@5", "%9", "r-1"))
    assert_equal "tmux attach -t @5", adapter(shell, env: { "TMUX" => "" }).focus(Wf::Adapter::Handle.new("@5", nil, "r-1"))
  end

  def test_the_tuis_host_is_tmux_inside_tmux_and_herdr_outside
    host = Wf::Muxes.host(INSIDE, invocation_dir: Dir.pwd)
    assert_instance_of Wf::Adapters::Tmux, host
    assert host.host?
    assert_includes host.capabilities, :notify
    assert_instance_of Wf::Adapters::Herdr, Wf::Muxes.host({}, invocation_dir: Dir.pwd)
    assert_instance_of Wf::Adapters::Herdr, Wf::Muxes.host({ "TMUX" => "" }, invocation_dir: Dir.pwd)
    refute Wf::Muxes.build(:tmux, env: INSIDE, invocation_dir: Dir.pwd).host?
  end

  def test_the_tuis_adapter_is_the_host
    assert_instance_of Wf::Adapters::Tmux, Wf::CLI.new(env: INSIDE, cwd: Dir.pwd).send(:tui_adapter)
    assert_instance_of Wf::Adapters::Herdr, Wf::CLI.new(env: {}, cwd: Dir.pwd).send(:tui_adapter)
  end

  # Cycle multiplexers 09: the TUI's n and y open `wf run` and `wf resume` in
  # a window of the TUI's own session.

  def test_the_host_launches_without_a_group_in_a_window_of_the_tuis_own_session
    with_tmp do |dir|
      shell = ScriptedShell.new do |args|
        case args.first
        when "display-message" then ["$7\n", "", 0]
        when "new-window" then ["$7 @12 %20 #{dir}\n", "", 0]
        end
      end
      env = { "PATH" => "/wf/exe:/usr/bin", "WF_STATE_DIR" => "/s", "TMUX_TMPDIR" => "/t" }
      h = adapter(shell, env: INSIDE, host: true).launch(command: "'/w/wf' run 'fix' 'x'", env: env, cwd: dir,
                                                          label: "wf run fix")
      assert_equal ["@12", "%20", nil], h.to_a
      assert_equal [["display-message", "-p", "-t", "%3", '#{session_id}'],
                    ["new-window", "-d", "-t", "$7:", "-n", "wf run fix", "-c", dir, "-e", "WF_STATE_DIR=/s",
                     "-e", "TMUX_TMPDIR=/t", "-P", "-F", "\#{session_id} \#{window_id} \#{pane_id} \#{pane_current_path}"],
                    ["send-keys", "-t", "%20", "-l", "export PATH='/wf/exe:/usr/bin'; '/w/wf' run 'fix' 'x'"],
                    %w[send-keys -t %20 Enter]], shell.calls
      assert_equal [INSIDE] * 4, shell.envs
    end
  end

  def test_the_hosts_window_opened_elsewhere_is_closed_and_refused
    shell = ScriptedShell.new do |args|
      case args.first
      when "display-message" then ["$7\n", "", 0]
      when "new-window" then ["$7 @12 %20 /\n", "", 0]
      end
    end
    e = assert_raises(Wf::Adapter::Error) do
      adapter(shell, env: INSIDE, host: true).launch(command: "wf", env: {}, cwd: "/nonexistent/x", label: "wf run fix")
    end
    assert_match(/opened the window in \/ instead of \/nonexistent\/x/, e.message)
    assert_equal %w[kill-window -t @12], shell.calls.last
  end

  def test_the_host_needs_the_tuis_pane_to_find_its_session
    e = assert_raises(Wf::Adapter::Error) do
      adapter(ScriptedShell.new { flunk "ran tmux" }, env: { "TMUX" => INSIDE["TMUX"] }, host: true)
        .launch(command: "wf", env: {}, cwd: Dir.pwd, label: "wf run fix")
    end
    assert_equal "tmux: TMUX_PANE is not set, so there is no session to open wf run fix in", e.message
  end

  def test_tmux_says_window_and_the_others_tab
    assert_equal "window", adapter(ScriptedShell.new).window_word
    assert_equal "tab", Wf::Adapters::Herdr.new(env: {}, invocation_dir: Dir.pwd).window_word
  end
end
