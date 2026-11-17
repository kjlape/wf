# frozen_string_literal: true

require "test_helper"
require "support/acceptance"

# One test per acceptance/<NNN-name>/ directory. These are breadcrumbs: if one
# fails, stop and talk to the owner before changing it.
class AcceptanceTest < Minitest::Test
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

  def check_events(at, expected)
    actual = at.normalized_events
    expected.each_with_index do |exp, i|
      act = actual[i] || flunk("missing event ##{i + 1} #{exp["type"]}; got:\n#{dump(actual)}")
      where = "event ##{i + 1} (#{exp["type"]})"
      assert_equal exp["type"], act["type"], "#{where}: type\n#{dump(actual)}"
      assert_equal exp.fetch("author", "runner"), act["author"], "#{where}: author"
      act_payload = act["payload"].dup
      exp_payload = resolve_any(exp["payload"], act_payload)
      if (includes = exp_payload.delete("prompt_includes"))
        prompt = act_payload.delete("prompt").to_s
        includes.each { |piece| assert_includes prompt, piece, "#{where}: prompt" }
      end
      assert_equal exp_payload, act_payload, "#{where}: payload"
    end
    assert_equal expected.size, actual.size, "event count\n#{dump(actual)}"
  end

  # An expected value "ANY" matches any non-null actual value.
  def resolve_any(expected, actual)
    case expected
    when "ANY" then actual.nil? ? expected : actual
    when Hash then expected.to_h { |k, v| [k, resolve_any(v, actual.is_a?(Hash) ? actual[k] : nil)] }
    when Array then expected.each_with_index.map { |v, i| resolve_any(v, actual.is_a?(Array) ? actual[i] : nil) }
    else expected
    end
  end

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

  def dump(events) = events.each_with_index.map { |e, i| "  #{i + 1} #{e["type"]} #{e["author"]} #{e["payload"]}" }.join("\n")
end
