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
end
