# frozen_string_literal: true

require "test_helper"
require "open3"
require "pty"
require "securerandom"
require "timeout"

# Requires tmux. Runs `mux :tmux` workflows through `wf run` with a stub agent
# (no model) on an isolated server, `-L wf-smoke-<n>`, killed in teardown;
# never the default one. Run with: rake smoke:tmux
class TmuxSmokeTest < Minitest::Test
  include WfTestHelpers

  STUB = File.expand_path("fixtures/stub-agent-tmux.sh", __dir__)
  WF = File.expand_path("../exe/wf", __dir__)
  NO_TMUX = { "TMUX" => nil, "TMUX_PANE" => nil }.freeze

  def setup
    _, _, st = Open3.capture3("tmux", "-V")
    skip "tmux is not available" unless st.success?
    @socket = "wf-smoke-#{SecureRandom.hex(4)}"
  rescue Errno::ENOENT
    skip "tmux is not installed"
  end

  # kill-server leaves the socket file behind.
  def teardown
    return unless @socket

    if @client
      Process.kill("TERM", @client)
      Process.wait(@client)
    end

    Open3.capture3(NO_TMUX, "tmux", "-L", @socket, "kill-server")
    path = File.join(ENV.fetch("TMUX_TMPDIR", "/tmp"), "tmux-#{Process.uid}", @socket)
    File.delete(path) if File.socket?(path)
  end

  def tmux(*args)
    out, err, st = Open3.capture3(NO_TMUX, "tmux", "-L", @socket, *args)
    flunk "tmux #{args.join(" ")}: #{err}" unless st.success?
    out
  end

  # Writes and trusts the workflow; yields the source, then forgets the
  # trust it planted.
  def with_workflow(dir, body)
    source = %(mux :tmux, socket: "#{@socket}"\n#{body})
    File.write(File.join(dir, "workflow.rb"), source)
    # The agent's `wf done` reads the real user-level trust dir.
    trust = Wf::Trust.from_env(ENV.to_h)
    digest = Wf::Loader.digest(source)
    record = File.join(trust.dir, digest)
    planted = !File.exist?(record)
    trust.trust!(digest, note: "wf tmux smoke test")
    yield
  ensure
    File.delete(record) if planted && record && File.exist?(record)
  end

  # Runs the workflow to its end; returns the run's events.
  def run_wf(dir, body)
    with_workflow(dir, body) do
      out, err, status = Timeout.timeout(90) { Open3.capture3(NO_TMUX, WF, "run", "fix", "smoke test", chdir: dir) }
      assert_ended_done(dir, status, out + err)
    end
  end

  def store(dir) = Wf::Store.new(File.join(dir, ".wf"), clock: Wf::Clock.new)

  def assert_ended_done(dir, status, output)
    run = store(dir).latest_run
    events = store(dir).events(run)
    assert status.success?, "wf failed (#{status.exitstatus}):\n#{output}\n#{events.map { |e| e["type"] }.join("\n")}"
    assert_equal({ "cause" => "done", "rc" => 0 }, events.last["payload"])
    [run, events]
  end

  # Waits until the run's log has n events of type; returns them.
  def await_events(dir, type, n = 1)
    Timeout.timeout(60) do
      loop do
        run = store(dir).latest_run
        found = run ? store(dir).events(run).select { |e| e["type"] == type } : []
        return found if found.size >= n

        sleep 0.1
      end
    end
  end

  # wf run, killed (-9) once the agent has its prompt; the run is left stale
  # with its turn open. Returns the run.
  def run_and_kill_the_runner(dir)
    pid = Process.spawn(NO_TMUX, WF, "run", "fix", "smoke test", chdir: dir, out: File::NULL, err: File::NULL)
    await_events(dir, "turn.started")
    sleep 1.5 # past the settle, so the prompt is pasted
    Process.kill("KILL", pid)
    Process.wait(pid)
    store(dir).latest_run
  end

  def resume_wf(dir, run)
    Open3.capture3(NO_TMUX, WF, "resume", run, chdir: dir)
  end

  GATED = <<~RUBY
    agent :dev, launch: %<launch>s

    workflow :fix do
      limits turn_timeout: 60
      step :build, by: :dev, prompt: "Build."
    end
  RUBY

  # Slice 07: the runner dies mid-turn; a new runner takes over the agent's
  # window, and the run ends done without a second window.
  def test_a_resumed_run_adopts_its_agents_window
    with_tmp do |dir|
      gate = File.join(dir, "gate")
      with_workflow(dir, format(GATED, launch: "#{STUB} #{gate}".inspect)) do
        run = run_and_kill_the_runner(dir)
        resumed = Thread.new { Timeout.timeout(90) { resume_wf(dir, run) } }
        adopted = await_events(dir, "session.opened", 2).last["payload"]
        assert adopted["adopted"], "the window was adopted"
        File.write(gate, "")
        out, err, status = resumed.value
        _, events = assert_ended_done(dir, status, out + err)
        opened = events.select { |e| e["type"] == "session.opened" }.map { |e| e["payload"].values_at("window_id", "adopted") }
        assert_equal [[opened[0][0], false], [opened[0][0], true]], opened
        assert_equal 1, tmux("list-windows", "-a").lines.size, "no second window"
      end
    end
  end

  # Slice 07: the runner and the tmux server both die mid-turn (as in a
  # reboot); the resume opens a new session under the same name and a new
  # window, and the run ends done.
  def test_a_resumed_run_whose_server_died_reopens_its_session_and_window
    with_tmp do |dir|
      gate = File.join(dir, "gate")
      with_workflow(dir, format(GATED, launch: "#{STUB} #{gate}".inspect)) do
        run = run_and_kill_the_runner(dir)
        name = tmux("ls", "-F", '#{session_name}').lines.map(&:chomp)
        Open3.capture3(NO_TMUX, "tmux", "-L", @socket, "kill-server")
        File.write(gate, "")
        out, err, status = Timeout.timeout(90) { resume_wf(dir, run) }
        _, events = assert_ended_done(dir, status, out + err)
        opened = events.select { |e| e["type"] == "session.opened" }.map { |e| e["payload"]["adopted"] }
        assert_equal [false, false], opened, "the lost window was reopened, not adopted"
        assert_equal name, tmux("ls", "-F", '#{session_name}').lines.map(&:chomp)
        last = events.select { |e| e["type"] == "session.opened" }.last["payload"]
        assert_equal [run], tmux("list-panes", "-t", last["window_id"], "-F", '#{@wf_run}').lines.map(&:chomp)
      end
    end
  end

  def test_a_one_step_run_ends_done_in_its_own_session
    with_tmp do |dir|
      run, events = run_wf(dir, %(agent :dev, launch: #{STUB.inspect}\n\nworkflow :fix do\n  limits turn_timeout: 60\n  step :build, by: :dev, prompt: "Say hi.\\nTwo lines."\nend\n))
      report = events.find { |e| e["type"] == "step.reported" }
      assert_equal "agent:#{run}/dev", report["author"]

      session = "wf-#{File.basename(dir).gsub(/[^A-Za-z0-9_-]/, "_")}-#{run}"
      assert_includes tmux("ls", "-F", '#{session_name}').lines.map(&:chomp), session
      group = events.find { |e| e["type"] == "group.opened" }["payload"]["group_id"]
      opened = events.find { |e| e["type"] == "session.opened" }["payload"]
      adapter = Wf::Adapters::Tmux.new(env: {}, invocation_dir: dir, socket: @socket)
      assert_equal({ "kind" => "tmux", "socket" => @socket },
                   events.find { |e| e["type"] == "workflow.bound" }.dig("payload", "mux"))
      assert_equal "tmux", opened["mux"]
      assert_match(/\A@\d+\z/, opened["window_id"])
      handle = Wf::Adapter::Handle.new(opened["window_id"], opened["pane_id"], run)
      assert adapter.window_exists?(handle), "the window was closed at run end"
      assert adapter.alive?(handle), "the stub agent still runs"
      assert_equal ["#{run}/dev|#{run}"], tmux("list-windows", "-t", group, "-F", '#{window_name}|#{@wf_run}').lines.map(&:chomp)
      refute adapter.window_exists?(Wf::Adapter::Handle.new(handle.window_id, handle.pane_id, "r-other"))
      adapter.close(handle)
      refute adapter.window_exists?(handle)
    end
  end

  def test_a_two_role_run_has_one_session_with_a_window_per_role
    with_tmp do |dir|
      body = <<~RUBY
        agent :dev,      launch: #{STUB.inspect}
        agent :reviewer, launch: #{STUB.inspect}

        workflow :fix do
          limits turn_timeout: 60
          step :build,  by: :dev,      prompt: "Build."
          step :review, by: :reviewer, prompt: "Review."
        end
      RUBY
      run, events = run_wf(dir, body)
      assert_equal 1, tmux("ls").lines.size
      group = events.find { |e| e["type"] == "group.opened" }["payload"]["group_id"]
      assert_equal ["#{run}/dev", "#{run}/reviewer"], tmux("list-windows", "-t", group, "-F", '#{window_name}').lines.map(&:chomp).sort
    end
  end

  # Cycle multiplexers 08: a client attached through script(1) in a pty, as
  # the spike did; what it draws goes to a typescript file.

  def wait_for(what, timeout: 5)
    deadline = Time.now + timeout
    until (got = yield)
      flunk "timed out waiting for #{what}" if Time.now > deadline
      sleep 0.05
    end
    got
  end

  # A detached session `a` and a client attached to it; returns the
  # typescript's path.
  def attach_a_client(dir)
    skip "script(1) is not installed" unless system("command -v script >/dev/null")
    tmux("new-session", "-d", "-s", "a", "-x", "80", "-y", "20")
    typescript = File.join(dir, "typescript")
    @client = Process.spawn(NO_TMUX, "script", "-qfc", "tmux -L #{@socket} attach -t a", typescript,
                            in: File::NULL, out: File::NULL, err: File::NULL)
    wait_for("the client") { !tmux("list-clients").empty? }
    typescript
  end

  # The env of a TUI running in session a's pane.
  def inside_a
    { "TMUX" => "#{tmux("display-message", "-p", '#{socket_path}').chomp},1,0",
      "TMUX_PANE" => tmux("list-panes", "-t", "a", "-F", '#{pane_id}').lines.first.chomp }
  end

  def test_the_tuis_host_notifies_the_attached_client
    with_tmp do |dir|
      typescript = attach_a_client(dir)
      host = Wf::Muxes.host(inside_a, invocation_dir: dir)
      host.notify(title: "wf: r-1 asked", body: "build: 100# sure?")
      wait_for("the message") { File.read(typescript).include?("wf: r-1 asked: build: 100# sure?") }
    end
  end

  def test_g_switches_the_tuis_client_to_the_runs_window_on_the_same_server
    with_tmp do |dir|
      attach_a_client(dir)
      _, window = tmux("new-session", "-d", "-s", "b", "-P", "-F", '#{session_id} #{window_id}').split
      tmux("set-option", "-w", "-t", window, "@wf_run", "r-1")
      run = Wf::Adapters::Tmux.new(env: inside_a, invocation_dir: dir, socket: @socket)
      handle = Wf::Adapter::Handle.new(window, nil, "r-1")
      assert run.window_exists?(handle)
      assert_nil run.focus(handle)
      assert_equal "b #{window}", tmux("list-clients", "-F", '#{session_name} #{window_id}').chomp

      outside = Wf::Adapters::Tmux.new(env: {}, invocation_dir: dir, socket: @socket)
      assert_equal "tmux -L #{@socket} attach -t #{window}", outside.focus(handle)
    end
  end

  def test_the_attach_command_attaches_and_selects_the_window
    with_tmp do |dir|
      tmux("new-session", "-d", "-s", "a", "-x", "80", "-y", "20")
      window = tmux("new-window", "-d", "-t", "a:", "-P", "-F", '#{window_id}').chomp
      command = Wf::Adapters::Tmux.new(env: {}, invocation_dir: dir, socket: @socket)
                                  .focus(Wf::Adapter::Handle.new(window, nil, nil))
      @client = Process.spawn(NO_TMUX, "script", "-qfc", command, File.join(dir, "typescript"),
                              in: File::NULL, out: File::NULL, err: File::NULL)
      wait_for("the client") { !tmux("list-clients").empty? }
      assert_equal "a #{window}", tmux("list-clients", "-F", '#{session_name} #{window_id}').chomp
    end
  end

  # Cycle multiplexers 09: the TUI, in session a's pane with no daemon, starts
  # and resumes runs in windows of session a; each run opens its own session.

  # The env of a TUI in session a's pane, with this process's PATH and HOME.
  def tui_env = ENV.to_h.except("TMUX", "TMUX_PANE").merge(inside_a)

  def windows_of_a = tmux("list-windows", "-t", "a", "-F", '#{window_id}|#{window_name}|#{@wf_run}').lines.map(&:chomp)

  def test_n_starts_wf_run_in_a_window_of_the_tuis_session_and_the_run_opens_its_own
    with_tmp do |dir|
      tmux("new-session", "-d", "-s", "a", "-x", "80", "-y", "20")
      first = windows_of_a
      with_workflow(dir, format(GATED, launch: STUB.inspect)) do
        env = tui_env
        r = Wf::Tui::StartRun.call(workflow: "fix", request: "smoke test", cwd: dir, env: env,
                                   adapter: Wf::Muxes.host(env, invocation_dir: dir), bin: File.dirname(WF))
        assert_instance_of Wf::Tui::StartRun::Ok, r, r.respond_to?(:message) && r.message
        assert_equal "window", r.word
        assert_equal first + ["#{r.tab}|wf run fix|"], windows_of_a, "a new untagged window in a"
        ended = await_events(dir, "run.ended").first
        assert_equal({ "cause" => "done", "rc" => 0 }, ended["payload"])
        run = store(dir).latest_run
        assert_equal ["a", "wf-#{File.basename(dir).gsub(/[^A-Za-z0-9_-]/, "_")}-#{run}"],
                     tmux("ls", "-F", '#{session_name}').lines.map(&:chomp).sort
      end
    end
  end

  def test_y_resumes_a_stale_run_in_a_window_of_the_tuis_session
    with_tmp do |dir|
      gate = File.join(dir, "gate")
      tmux("new-session", "-d", "-s", "a", "-x", "80", "-y", "20")
      with_workflow(dir, format(GATED, launch: "#{STUB} #{gate}".inspect)) do
        run = run_and_kill_the_runner(dir)
        env = tui_env
        r = Wf::Tui::StartRun.resume(run: run, cwd: dir, env: env, adapter: Wf::Muxes.host(env, invocation_dir: dir),
                                     bin: File.dirname(WF))
        assert_instance_of Wf::Tui::StartRun::ResumeOk, r, r.respond_to?(:message) && r.message
        assert_includes windows_of_a, "#{r.tab}|wf resume #{run}|"
        assert await_events(dir, "session.opened", 2).last.dig("payload", "adopted"), "the agent's window was adopted"
        File.write(gate, "")
        ended = await_events(dir, "run.ended").first # the killed runner wrote none
        assert_equal({ "cause" => "done", "rc" => 0 }, ended["payload"])
      end
    end
  end

  # Cycle detach: a run on tmux moves to the daemon as one on herdr does. The
  # runner is in a pty of its own, the daemon in a thread, its children the
  # real wf; state, config and home are the test's.
  def with_daemon(dir)
    env = { "HOME" => dir, "XDG_STATE_HOME" => File.join(dir, "s"), "XDG_CONFIG_HOME" => File.join(dir, "c"),
            "PATH" => ENV.fetch("PATH"), "TMUX_TMPDIR" => ENV.fetch("TMUX_TMPDIR") }
    daemon = Wf::Daemon.new(env: env, out: StringIO.new, signals: [], wf_argv: [WF])
    thread = Thread.new { daemon.run }
    wait_for("the daemon") { Wf::Daemon::Client.running?(env) }
    yield env
  ensure
    daemon&.stop
    registry = Wf::Daemon::Registry.new(Wf::Daemon::Paths.new(env).held_dir)
    registry.all.filter_map { |e| e["pid"] }.each do |pid|
      Process.kill("KILL", -pid)
    rescue Errno::ESRCH, Errno::EPERM
      nil
    end
    thread&.join(5)
  end

  # wf run in a pty, until block is true of its run's events; then Ctrl-\,
  # and what the terminal showed once it was free.
  def run_and_press_the_key(dir, env, &ready)
    source = File.read(File.join(dir, "workflow.rb"))
    Wf::Trust.from_env(env).trust!(Wf::Loader.digest(source))
    master, keyboard, pid = PTY.spawn(env, WF, "run", "fix", "smoke test", chdir: dir, unsetenv_others: true)
    screen = +""
    reader = Thread.new do
      loop { screen << master.readpartial(4096).delete("\r") }
    rescue IOError, Errno::EIO
      nil
    end
    run = wait_for("the run", timeout: 30) do
      id = store(dir).latest_run
      id if id && ready.call(store(dir).events(id))
    end
    keyboard.write("\x1C")
    status = wait_for("the terminal\n#{screen}", timeout: 60) { Process.wait2(pid, Process::WNOHANG)&.last }
    pid = nil
    assert_equal 0, status.exitstatus, screen
    run
  ensure
    if pid
      Process.kill("KILL", pid)
      Process.wait(pid)
    end
    reader&.kill
    [master, keyboard].each { |io| io&.close }
  end

  def write_workflow(dir, body) = File.write(File.join(dir, "workflow.rb"), %(mux :tmux, socket: "#{@socket}"\n#{body}))

  def test_a_detached_runs_window_is_adopted_by_the_daemon_with_no_new_prompt
    with_tmp do |dir|
      gate = File.join(dir, "gate")
      write_workflow(dir, format(GATED, launch: "#{STUB} #{gate}".inspect))
      with_daemon(dir) do |env|
        pasted = nil
        run = run_and_press_the_key(dir, env) do |events|
          pasted ||= Time.now if events.any? { |e| e["type"] == "turn.started" }
          pasted && Time.now - pasted > 2 # past the settle, so the prompt is pasted
        end
        detached = store(dir).events(run).find { |e| e["type"] == "run.detached" } or flunk("no run.detached")
        assert_equal %w[key agent], detached["payload"].values_at("via", "waiting")
        opened = await_events(dir, "session.opened", 2).map { |e| e["payload"].values_at("window_id", "adopted") }
        assert_equal [[opened[0][0], false], [opened[0][0], true]], opened
        File.write(gate, "")
        assert_equal({ "cause" => "done", "rc" => 0 }, await_events(dir, "run.ended").first["payload"])
        assert_equal 1, store(dir).events(run).count { |e| e["type"] == "turn.started" }, "no new prompt"
        assert_equal 1, tmux("list-windows", "-a").lines.size, "no second window"
      end
    end
  end

  # Before its first agent: the daemon's runner kills the session's initial window.
  def test_a_run_detached_before_its_first_agent_leaves_no_stray_window
    with_tmp do |dir|
      gate = File.join(dir, "gate")
      write_workflow(dir, <<~RUBY)
        agent :dev, launch: #{STUB.inspect}
        script :wait, run: 'until [ -f "#{gate}" ]; do sleep 0.1; done'

        workflow :fix do
          limits turn_timeout: 60
          step :wait, by: :wait
          step :build, by: :dev, prompt: "Build."
        end
      RUBY
      with_daemon(dir) do |env|
        opener = Thread.new { sleep(0.1) until File.exist?(File.join(dir, "pressed")); sleep 0.5; File.write(gate, "") }
        run = run_and_press_the_key(dir, env) do |events|
          started = events.any? { |e| e["type"] == "script.started" }
          File.write(File.join(dir, "pressed"), "") if started
          started
        end
        opener.join
        assert_equal({ "cause" => "done", "rc" => 0 }, await_events(dir, "run.ended").first["payload"])
        assert_includes store(dir).events(run).map { |e| e["type"] }, "run.detached"
        assert_equal ["#{run}/dev|#{run}"], tmux("list-windows", "-a", "-F", '#{window_name}|#{@wf_run}').lines.map(&:chomp)
      end
    end
  end

  # A server keeps the environment of what started it, for every window: the
  # daemon's child's WF_STATE_DIR is one project's root, where the owner may
  # open a window of another. The agent's own window has it.
  def test_a_server_the_daemons_child_starts_has_no_wf_state_dir
    with_tmp do |dir|
      write_workflow(dir, format(GATED, launch: STUB.inspect))
      with_daemon(dir) do |env|
        Wf::Trust.from_env(env).trust!(Wf::Loader.digest(File.read(File.join(dir, "workflow.rb"))))
        out, err, st = Open3.capture3(env, WF, "run", "fix", "--background", "x", chdir: dir, unsetenv_others: true)
        assert st.success?, out + err
        assert_equal({ "cause" => "done", "rc" => 0 }, await_events(dir, "run.ended").first["payload"])
        refute_match(/^WF_(STATE_DIR|DAEMON)/, tmux("show-environment", "-g"))
      end
    end
  end
end
