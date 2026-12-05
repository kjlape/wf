# frozen_string_literal: true

require "test_helper"
require "open3"
require "prism"

# bin/homebrew-formula: the tap's Formula/wf.rb for a release: the tag's
# source tarball, and wf's runtime gems as resources checked against
# Gemfile.lock's CHECKSUMS, installed with the release's own bin/install-gem.
class HomebrewFormulaTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  SCRIPT = File.join(ROOT, "bin", "homebrew-formula")
  SHA = "a" * 64

  def formula(*args)
    Open3.capture3(RbConfig.ruby, SCRIPT, *args, chdir: ROOT)
  end

  def rendered
    out, err, st = formula("v#{Wf::VERSION}", SHA, "--repo", "acme/wf")
    assert st.success?, err
    out
  end

  def test_the_formula_is_ruby
    assert Prism.parse(rendered).success?
  end

  def test_the_source_is_the_tags_tarball
    out = rendered
    assert_includes out, %(url "https://github.com/acme/wf/archive/refs/tags/v#{Wf::VERSION}.tar.gz")
    assert_includes out, %(sha256 "#{SHA}")
    assert_includes out, %(homepage "https://github.com/acme/wf")
    assert_includes out, %(depends_on "ruby")
  end

  # wf's runtime gems, and only them, each pinned to the lockfile's checksum.
  def test_resources_are_the_runtime_gems_from_the_lockfile
    out = rendered
    lock = File.read(File.join(ROOT, "Gemfile.lock"))
    names = out.scan(/resource "([^"]+)"/).flatten
    assert_equal %w[tty-cursor tty-reader tty-screen wisper], names.sort
    names.each do |name|
      version, sha = lock.match(/^  #{Regexp.escape(name)} \(([^)]+)\) sha256=(\h+)$/).captures
      assert_includes out, %(url "https://rubygems.org/downloads/#{name}-#{version}.gem")
      assert_includes out, %(sha256 "#{sha}")
    end
  end

  def test_it_installs_with_the_releases_own_installer
    out = rendered
    assert_includes out, %("bin/install-gem", "wf.gem", "--build", "homebrew", "--local", "--cache", gems.to_s,)
    assert_includes out, %("--ruby", ruby)
    assert_includes out, %(shell_output("\#{bin}/wf --version"))
  end

  def test_a_tag_that_is_not_this_version_is_refused
    _, err, st = formula("v0.0.1", SHA)
    assert_equal 1, st.exitstatus
    assert_includes err, "tag v0.0.1 is not wf #{Wf::VERSION}"
  end

  def test_a_sha256_that_is_not_one_is_refused
    _, err, st = formula("v#{Wf::VERSION}", "nope")
    assert_equal 64, st.exitstatus
    assert_includes err, "usage: bin/homebrew-formula <tag> <sha256> [--repo <owner/name>]"
  end
end
