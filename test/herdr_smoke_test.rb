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
      source = %(agent :dev, launch: #{STUB.inspect}\n\nworkflow :fix do\n  limits turn_timeout: 60\n  step :build, by: :dev, prompt: "Say hi."\nend\n)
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
      assert adapter.window_exists?(Wf::Adapter::Handle.new(opened["tab_id"])), "the tab was closed at run end"
      assert adapter.alive?(Wf::Adapter::Handle.new(opened["tab_id"], opened["pane_id"]))
    ensure
      File.delete(record) if planted && record && File.exist?(record)
      adapter&.close(Wf::Adapter::Handle.new(opened["tab_id"], opened["pane_id"])) if opened
    end
  end
  
  def test_worktree_run_opens_a_linked_workspace
    with_tmp do |dir|
      git = ->(*a) { Open3.capture3("git", "-C", dir, *a).last.success? || flunk("git #{a.join(" ")}") }
      source = %(worktree\nagent :dev, launch: #{STUB.inspect}\n\nworkflow :fix do\n  limits turn_timeout: 60\n  step :build, by: :dev, prompt: "Say hi."\nend\n)
      File.write(File.join(dir, "workflow.rb"), source)
      git.call("init", "--quiet")
      git.call("add", "workflow.rb")
      git.call("-c", "user.name=wf", "-c", "user.email=wf@example.invalid", "commit", "--quiet", "-m", "init")
      trust = Wf::Trust.from_env(ENV.to_h)
      digest = Wf::Loader.digest(source)
      record = File.join(trust.dir, digest)
      planted = !File.exist?(record)
      trust.trust!(digest, note: "wf smoke test")

      out, err, status = Timeout.timeout(90) { Open3.capture3(WF, "run", "fix", "smoke test", chdir: dir) }
      store = Wf::Store.new(File.join(dir, ".wf"), clock: Wf::Clock.new)
      run = store.latest_run
      events = store.events(run)
      by_type = events.group_by { |e| e["type"] }
      assert status.success?, "wf run failed (#{status.exitstatus}):\n#{out}#{err}\n#{events.map { |e| e["type"] }.join("\n")}"

      wt = by_type.fetch("worktree.created").first["payload"]
      group = by_type.fetch("group.opened").first["payload"]["group_id"]
      opened = by_type.fetch("session.opened").first["payload"]
      assert_equal File.join(dir, ".wf", "worktrees", run), wt["path"]
      assert_equal wt["path"], opened["cwd"]
      assert opened["tab_id"].start_with?("#{group}:"), "tab #{opened["tab_id"]} is not in workspace #{group}"
      assert_equal "stub", store.blob(by_type.fetch("step.reported").first["payload"]["text_ref"])

      tabs = JSON.parse(Open3.capture3("herdr", "tab", "list", "--workspace", group).first).dig("result", "tabs")
      assert_equal [opened["tab_id"]], tabs.map { |t| t["tab_id"] }, "the workspace's initial shell tab was not closed"
      listing = JSON.parse(Open3.capture3("herdr", "worktree", "list", "--workspace", group).first).dig("result", "worktrees")
      assert(listing.any? { |w| w["path"] == wt["path"] && w["open_workspace_id"] == group })
    ensure
      File.delete(record) if planted && record && File.exist?(record)
      Open3.capture3("herdr", "workspace", "close", group) if group
    end
  end
  def test_two_roles_open_two_tabs_in_one_linked_workspace
    with_tmp do |dir|
      git = ->(*a) { Open3.capture3("git", "-C", dir, *a).last.success? || flunk("git #{a.join(" ")}") }
      source = %(worktree\nagent :dev, launch: #{STUB.inspect}\nagent :reviewer, launch: #{STUB.inspect}\n\n) +
               %(workflow :fix do\n  limits turn_timeout: 60\n  step :build, by: :dev, prompt: "Say hi."\n  step :review, by: :reviewer, prompt: "Say ok."\nend\n)
      File.write(File.join(dir, "workflow.rb"), source)
      git.call("init", "--quiet")
      git.call("add", "workflow.rb")
      git.call("-c", "user.name=wf", "-c", "user.email=wf@example.invalid", "commit", "--quiet", "-m", "init")
      trust = Wf::Trust.from_env(ENV.to_h)
      digest = Wf::Loader.digest(source)
      record = File.join(trust.dir, digest)
      planted = !File.exist?(record)
      trust.trust!(digest, note: "wf smoke test")

      out, err, status = Timeout.timeout(120) { Open3.capture3(WF, "run", "fix", "smoke test", chdir: dir) }
      store = Wf::Store.new(File.join(dir, ".wf"), clock: Wf::Clock.new)
      run = store.latest_run
      events = store.events(run)
      by_type = events.group_by { |e| e["type"] }
      assert status.success?, "wf run failed (#{status.exitstatus}):\n#{out}#{err}\n#{events.map { |e| e["type"] }.join("\n")}"

      group = by_type.fetch("group.opened").first["payload"]["group_id"]
      opened = by_type.fetch("session.opened").map { |e| e["payload"] }
      assert_equal %w[dev reviewer], opened.map { |o| o["role"] }
      assert_equal 2, opened.map { |o| o["tab_id"] }.uniq.size, "each role has its own tab"
      opened.each { |o| assert o["tab_id"].start_with?("#{group}:"), "tab #{o["tab_id"]} is not in workspace #{group}" }
      assert_equal ["agent:#{run}/dev", "agent:#{run}/reviewer"], by_type.fetch("step.reported").map { |e| e["author"] }

      tabs = JSON.parse(Open3.capture3("herdr", "tab", "list", "--workspace", group).first).dig("result", "tabs")
      assert_equal opened.map { |o| o["tab_id"] }.sort, tabs.map { |t| t["tab_id"] }.sort,
                   "the workspace should hold exactly the two role tabs (its shell tab closed once)"
    ensure
      File.delete(record) if planted && record && File.exist?(record)
      Open3.capture3("herdr", "workspace", "close", group) if group
    end
  end
end
