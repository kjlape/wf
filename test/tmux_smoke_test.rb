# frozen_string_literal: true

require "test_helper"
require "open3"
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

  # Runs the workflow to its end; returns the run's events.
  def run_wf(dir, body)
    source = %(mux :tmux, socket: "#{@socket}"\n#{body})
    File.write(File.join(dir, "workflow.rb"), source)
    # The agent's `wf done` reads the real user-level trust dir.
    trust = Wf::Trust.from_env(ENV.to_h)
    digest = Wf::Loader.digest(source)
    record = File.join(trust.dir, digest)
    planted = !File.exist?(record)
    trust.trust!(digest, note: "wf tmux smoke test")
    out, err, status = Timeout.timeout(90) { Open3.capture3(NO_TMUX, WF, "run", "fix", "smoke test", chdir: dir) }
    store = Wf::Store.new(File.join(dir, ".wf"), clock: Wf::Clock.new)
    events = store.events(store.latest_run)
    assert status.success?, "wf run failed (#{status.exitstatus}):\n#{out}#{err}\n#{events.map { |e| e["type"] }.join("\n")}"
    assert_equal({ "cause" => "done", "rc" => 0 }, events.last["payload"])
    [store.latest_run, events]
  ensure
    File.delete(record) if planted && record && File.exist?(record)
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
end
