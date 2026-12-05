# frozen_string_literal: true

require "test_helper"
require "digest"
require "rubygems/package"

# `wf self-update`: the latest (or a named) release's wf.gem, checked against
# its sha256 and installed beside the running wf with Wf::Install.
class SelfUpdateTest < Minitest::Test
  include WfTestHelpers

  BASE = "https://example.test/wf/releases"

  # A wf.gem that says it is `version`, and nothing else.
  def gem_bytes(version, name: "wf")
    spec = Gem::Specification.new do |s|
      s.name = name
      s.version = version
      s.summary = "test"
      s.authors = ["test"]
      s.files = []
    end
    Dir.mktmpdir do |dir|
      Dir.chdir(dir) { File.binread(Gem::Package.build(spec)) }
    end
  end

  # Serves files by URL; records what was asked for and what was installed.
  def updater(files, current: "0.3.0", installed: true, failing_local: false, build: "release")
    @fetched = []
    @installs = []
    fetch = lambda do |url|
      @fetched << url
      files.fetch(url) { raise Wf::SelfUpdate::Error, "wf: #{url}: 404" }
    end
    install = lambda do |gem:, local:|
      @installs << { version: Gem::Package.new(gem).spec.version.to_s, local: local }
      raise Wf::Install::Failed, "offline" if local && failing_local

      ["installed wf #{@installs.last[:version]} (release) at /x/bin/wf"]
    end
    Wf::SelfUpdate.new(base: BASE, current: current, installed: installed, build: build, fetch: fetch,
                       install: install)
  end

  def release(version, at: "#{BASE}/latest/download")
    bytes = gem_bytes(version)
    { "#{at}/wf.gem" => bytes, "#{at}/wf.gem.sha256" => "#{Digest::SHA256.hexdigest(bytes)}  wf.gem\n" }
  end

  def test_installs_the_latest_release_when_it_is_newer
    up = updater(release("0.4.0"))
    lines = up.call
    assert_equal [{ version: "0.4.0", local: true }], @installs
    assert_equal ["installed wf 0.4.0 (release) at /x/bin/wf", "  was wf 0.3.0"], lines
  end

  def test_nothing_when_the_latest_is_what_is_installed
    lines = updater(release("0.3.0")).call
    assert_empty @installs
    assert_equal ["wf 0.3.0 is the latest release; nothing to do"], lines
  end

  def test_nothing_when_the_installed_wf_is_newer_than_the_latest
    lines = updater(release("0.2.0")).call
    assert_empty @installs
    assert_equal ["wf 0.3.0 is newer than the latest release (0.2.0); nothing to do"], lines
  end

  # --to names a release, older or newer: how to go back.
  def test_to_installs_a_named_release
    up = updater(release("0.2.0", at: "#{BASE}/download/v0.2.0"))
    up.call(to: "0.2.0")
    assert_equal [{ version: "0.2.0", local: true }], @installs
  end

  def test_to_the_installed_version_does_nothing
    lines = updater(release("0.3.0", at: "#{BASE}/download/v0.3.0")).call(to: "0.3.0")
    assert_empty @installs
    assert_equal ["wf 0.3.0 is already installed; nothing to do"], lines
  end

  def test_a_gem_that_does_not_match_its_sha256_is_refused
    files = release("0.4.0")
    files["#{BASE}/latest/download/wf.gem.sha256"] = "#{"0" * 64}  wf.gem\n"
    err = assert_raises(Wf::SelfUpdate::Error) { updater(files).call }
    assert_match(/does not match its sha256/, err.message)
    assert_empty @installs
  end

  def test_a_gem_that_is_not_wf_is_refused
    bytes = gem_bytes("9.0.0", name: "other")
    files = { "#{BASE}/latest/download/wf.gem" => bytes,
              "#{BASE}/latest/download/wf.gem.sha256" => Digest::SHA256.hexdigest(bytes) }
    err = assert_raises(Wf::SelfUpdate::Error) { updater(files).call }
    assert_match(/is other 9.0.0, not wf/, err.message)
  end

  # Offline first, from the running wf's own gem cache; rubygems.org only
  # when that cannot resolve (a release with a new dependency).
  def test_falls_back_to_rubygems_when_the_cache_is_not_enough
    updater(release("0.4.0"), failing_local: true).call
    assert_equal [{ version: "0.4.0", local: true }, { version: "0.4.0", local: false }], @installs
  end

  def test_a_checkout_is_not_updated
    err = assert_raises(Wf::SelfUpdate::Error) { updater(release("0.4.0"), installed: false).call }
    assert_match(/runs from a checkout/, err.message)
    assert_empty @fetched
  end

  # Homebrew owns its install: brew upgrades it, not wf.
  def test_a_homebrew_install_is_left_to_brew
    err = assert_raises(Wf::SelfUpdate::Error) { updater(release("0.4.0"), build: "homebrew").call }
    assert_match(/installed by Homebrew; update it with brew upgrade wf/, err.message)
    assert_empty @fetched
  end

  def test_the_cli_says_usage_for_bad_arguments
    errio = StringIO.new
    assert_equal 64, Wf::CLI.new(env: {}, err: errio).call(%w[self-update --to])
    assert_includes errio.string, "usage: wf self-update [--to <version>]"
  end

  def test_the_cli_from_a_checkout_says_how_to_update_it
    errio = StringIO.new
    assert_equal 1, Wf::CLI.new(env: { "WF_RELEASES" => "file:///nowhere" }, err: errio).call(%w[self-update])
    assert_includes errio.string, "runs from a checkout"
    assert_includes errio.string, "bin/install"
  end
end
