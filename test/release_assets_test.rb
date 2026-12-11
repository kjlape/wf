# frozen_string_literal: true

require "test_helper"
require "digest"
require "open3"
require "rubygems/package"

# bin/release-assets: what a release uploads, as `wf self-update` reads it:
# wf.gem and wf.gem.sha256, for a tag that names this wf's version.
class ReleaseAssetsTest < Minitest::Test
  include WfTestHelpers

  ROOT = File.expand_path("..", __dir__)
  SCRIPT = File.join(ROOT, "bin", "release-assets")

  def release(*args)
    Open3.capture3(RbConfig.ruby, SCRIPT, *args, chdir: ROOT)
  end

  def test_builds_the_gem_and_its_sha256_for_the_version_tag
    with_tmp do |tmp|
      out, err, st = release("v#{Wf::VERSION}", tmp)
      assert st.success?, "#{out}\n#{err}"
      gem = File.join(tmp, "wf.gem")
      assert_equal "wf", Gem::Package.new(gem).spec.name
      assert_equal Wf::VERSION, Gem::Package.new(gem).spec.version.to_s
      # sha256sum's format, so `sha256sum -c wf.gem.sha256` checks it too.
      assert_equal "#{Digest::SHA256.file(gem).hexdigest}  wf.gem\n", File.read(File.join(tmp, "wf.gem.sha256"))
      assert_equal %w[install.sh wf.gem wf.gem.sha256], Dir.children(tmp).sort
      # The installer `curl .../latest/download/install.sh | sh` gets.
      assert_equal File.read(File.join(ROOT, "install.sh")), File.read(File.join(tmp, "install.sh"))
    end
  end

  def test_makes_the_directory_however_deep
    with_tmp do |tmp|
      dir = File.join(tmp, "releases", "latest", "download")
      _, err, st = release("v#{Wf::VERSION}", dir)
      assert st.success?, err
      assert File.file?(File.join(dir, "wf.gem"))
    end
  end

  def test_a_tag_that_is_not_this_version_is_refused
    with_tmp do |tmp|
      _, err, st = release("v0.0.1", tmp)
      assert_equal 1, st.exitstatus
      assert_includes err, "tag v0.0.1 is not wf #{Wf::VERSION}"
      assert_empty Dir.children(tmp)
    end
  end

  # The workflow publishes on a version tag, through bin/release-assets, the
  # two files Wf::SelfUpdate fetches, once every shard of the tests has passed.
  def test_the_release_workflow_publishes_what_self_update_fetches
    flow = YAML.safe_load_file(File.join(ROOT, ".github", "workflows", "release.yml"))
    assert_equal({ "push" => { "tags" => ["v*"] }, "workflow_dispatch" => nil }, flow["on"] || flow[true])
    tests = flow.dig("jobs", "test")
    shards = tests.dig("strategy", "matrix", "shard")
    assert_equal (1..shards.size).to_a, shards
    assert_equal "${{ matrix.shard }}/#{shards.size}", tests.dig("env", "SHARD")
    runs = tests["steps"].filter_map { |s| s["run"] }
    assert_operator runs.index("bundle install"), :<, runs.index { |r| r.include?("rake test") }
    assert_equal "test", flow.dig("jobs", "release", "needs")
    earlier, *steps = tests["steps"]
    assert_includes earlier["run"], "head_sha=$GITHUB_SHA&status=success"
    assert_equal ["steps.earlier.outputs.passed == '0'"], steps.map { |s| s["if"] }.uniq, "skipped only for a commit that passed"
    runs = flow.dig("jobs", "release", "steps").filter_map { |s| s["run"] }.join("\n")
    assert_includes runs, 'bin/release-assets "$TAG" dist'
    assert_includes runs, "gh release create \"$TAG\" dist/wf.gem dist/wf.gem.sha256 dist/install.sh"
  end

  # Then the tap's formula, from the tarball GitHub serves for the tag; only
  # when the tap's token is there, so a release works before a tap does.
  def test_the_release_workflow_updates_the_homebrew_tap
    flow = YAML.safe_load_file(File.join(ROOT, ".github", "workflows", "release.yml"))
    step = flow.dig("jobs", "release", "steps").find { |s| s["name"] == "Update the Homebrew tap" }
    assert step
    assert_equal "github.event_name == 'push' && env.HOMEBREW_TAP_TOKEN != ''", step["if"]
    assert_includes step["run"], 'bin/homebrew-formula "$TAG" "$sha" --repo "$GITHUB_REPOSITORY" > tap/Formula/wf.rb'
    assert_includes step["run"], "archive/refs/tags/$TAG.tar.gz"
  end

  # Run by hand (workflow_dispatch), it is a dry run: the tests and the assets
  # for the tag VERSION would get, and nothing published.
  def test_a_dry_run_builds_for_this_version_and_publishes_nothing
    flow = YAML.safe_load_file(File.join(ROOT, ".github", "workflows", "release.yml"))
    steps = flow.dig("jobs", "release", "steps")
    publishing = steps.select { |s| s["run"].to_s.match?(/gh release create|git -C tap push/) }
    assert_equal 2, publishing.size
    publishing.each { |s| assert_includes s["if"].to_s, "github.event_name == 'push'" }
    tag = steps.find { |s| s["name"] == "Tag" }
    out, st = Open3.capture2e({ "EVENT" => "workflow_dispatch", "REF_NAME" => "some-branch", "GITHUB_ENV" => File::NULL },
                              "bash", "-e", "-c", tag["run"].sub(">> \"$GITHUB_ENV\"", ""), chdir: ROOT)
    assert st.success?, out
    assert_equal "TAG=v#{Wf::VERSION}\n", out
  end

  def test_says_how_to_use_it
    _, err, st = release
    assert_equal 64, st.exitstatus
    assert_includes err, "usage: bin/release-assets <tag> <dir>"
  end
end
