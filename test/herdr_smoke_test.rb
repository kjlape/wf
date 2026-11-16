# frozen_string_literal: true

require "test_helper"
require "open3"
require "timeout"

# Requires a running herdr. Launches a real tab with a stub agent (no model)
# through `wf run`, and checks the result lands, the run ends done, and the
# tab is left open. Run with: rake smoke
class HerdrSmokeTest < Minitest::Test
  include WfTestHelpers

  STUB = File.expand_path("fixtures/stub-agent.sh", __dir__)
  WF = File.expand_path("../exe/wf", __dir__)

  def setup
    _, _, st = Open3.capture3("herdr", "status", "--json")
    skip "herdr is not available" unless st.success?
  rescue Errno::ENOENT
    skip "herdr is not installed"
  end

  def test_stub_agent_round_trip
    with_tmp do |dir|
      source = %(agent :dev, launch: #{STUB.inspect}\n\nworkflow :fix do\n  step :build, by: :dev, prompt: "Say hi."\nend\n)
      File.write(File.join(dir, "workflow.rb"), source)
      # The agent's tab does not inherit this process's env, so trust must be
      # recorded in the real user-level trust dir the agent's `wf done` reads.
      env = {}
      trust = Wf::Trust.from_env(ENV.to_h)
      digest = Wf::Loader.digest(source)
      record = File.join(trust.dir, digest)
      planted = !File.exist?(record)
      trust.trust!(digest, note: "wf smoke test")

      out = err = status = nil
      Timeout.timeout(90) do
        out, err, status = Open3.capture3(env, WF, "run", "fix", "smoke test", chdir: dir)
      end
      store = Wf::Store.new(File.join(dir, ".wf"), clock: Wf::Clock.new)
      run = store.latest_run
      events = store.events(run)
      types = events.map { |e| e["type"] }
      assert status.success?, "wf run failed (#{status.exitstatus}):\n#{out}#{err}\n#{types.join("\n")}"

      report = events.find { |e| e["type"] == "step.reported" }
      assert report, "no step.reported landed:\n#{types.join("\n")}"
      assert_equal "agent:#{run}/dev", report["author"]
      assert_equal "stub", store.blob(report["payload"]["text_ref"])
      assert_equal({ "cause" => "done", "rc" => 0 }, events.last["payload"])
      assert_includes types, "agent.signaled"

      opened = events.find { |e| e["type"] == "session.opened" }["payload"]
      adapter = Wf::Adapters::Herdr.new(env: ENV.to_h, invocation_dir: dir)
      assert adapter.tab_exists?(opened["tab_id"]), "the tab was closed at run end"
      assert adapter.alive?(Wf::Adapter::Handle.new(opened["tab_id"], opened["pane_id"]))
    ensure
      File.delete(record) if planted && record && File.exist?(record)
      adapter&.close(Wf::Adapter::Handle.new(opened["tab_id"], opened["pane_id"])) if opened
    end
  end
end
