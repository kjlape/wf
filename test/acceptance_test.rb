# frozen_string_literal: true

require "test_helper"
require "support/acceptance"

# One test per acceptance/<NNN-name>/ directory. These are breadcrumbs: if one
# fails, stop and talk to the owner before changing it.
class AcceptanceTest < Minitest::Test
  include CheckEvents

  ROOT = File.expand_path("../acceptance", __dir__)
  HELLO_WORLD_BUDGET = 4

  Dir[File.join(ROOT, "*/")].sort.each do |dir|
    name = File.basename(dir)
    define_method("test_#{name.tr("-", "_")}") do
      Dir.mktmpdir("wf-at") do |tmp|
        at = AcceptanceRun.new(dir, File.realpath(tmp)).call
        check_events(at, YAML.load_file(File.join(dir, "expected_events.yml")))
        actual = at.normalized_projection
        assert_equal resolve_any(YAML.load_file(File.join(dir, "expected_projection.yml")), actual), actual,
                     "#{name}: projection"
        check_worktrees(at)
        if (expected = at.script["expect_post_results"])
          assert_equal expected, at.adapter.post_results, "#{name}: post exit codes seen by the fake agent"
        end
        assert_equal 0, at.adapter.unplayed, "#{name}: script actions left unplayed"
        assert_equal 0, at.owner.unplayed, "#{name}: owner actions left unplayed"
        if (expected = at.script["expect_answer_results"])
          assert_equal expected, at.owner.results, "#{name}: wf answer exit codes seen by the fake owner"
        end
        if (expected = at.script["expect_ask_results"])
          assert_equal expected, at.adapter.ask_results, "#{name}: wf ask exit codes seen by the fake agent"
        end
        if (expected = at.script["expect_reply_results"])
          assert_equal expected, at.owner.reply_results, "#{name}: wf reply exit codes seen by the fake owner"
        end
        assert_equal at.events.each_index.map { |i| i + 1 }, at.events.map { |e| e["seq"] }, "#{name}: seq"
        owner = at.events.select { |e| e["author"] == "owner" }.map { |e| e["seq"] }
        assert_equal owner, owner & Wf::Signatures.verified(at.events).to_a, "#{name}: every owner event is signed"
      end
    end
  end

  def test_hello_world_stays_within_its_line_budget
    lines = File.readlines(File.join(ROOT, "001-hello-world", "workflow.rb"))
                .map(&:strip).reject { |l| l.empty? || l.start_with?("#") }
    assert_operator lines.size, :<=, HELLO_WORLD_BUDGET,
                    "the hello-world workflow is #{lines.size} lines; the budget is #{HELLO_WORLD_BUDGET}"
  end

  private

  # Every recorded worktree is a real linked worktree of the test repo, on
  # its recorded branch and head, and sessions that run in it say so.
  def check_worktrees(at)
    at.events.select { |e| e["type"] == "worktree.created" }.each do |e|
      p = e["payload"]
      assert Dir.exist?(p["path"]), "worktree #{p["path"]} does not exist"
      listing = at.git("worktree", "list", "--porcelain")
      assert_includes listing, "worktree #{p["path"]}\nHEAD #{p["head"]}\nbranch refs/heads/#{p["branch"]}\n"
      launches = at.adapter.launches
      refute_empty launches
      launches.each do |l|
        assert l[:cwd].start_with?(p["path"]), "agent cwd #{l[:cwd]} is outside the run's worktree"
        assert_equal p["path"], l[:env]["WF_WORKTREE"]
      end
    end
  end
end
