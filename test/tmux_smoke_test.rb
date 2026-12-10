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
end
