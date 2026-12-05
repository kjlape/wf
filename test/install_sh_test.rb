# frozen_string_literal: true

require "test_helper"
require "digest"
require "open3"

# install.sh, for `curl -fsSL .../install.sh | sh`: a release's wf.gem,
# checked against its sha256, installed with the Wf::Install inside it, so
# the result is the wf bin/install-gem makes and `wf self-update` updates.
class InstallShTest < Minitest::Test
  include WfTestHelpers

  ROOT = File.expand_path("..", __dir__)
  SCRIPT = File.join(ROOT, "install.sh")
  DEPS = %w[tty-cursor tty-reader tty-screen wisper].freeze

  # A releases page with `at` (latest/download or download/v<x>) holding
  # this checkout's wf.gem and its sha256; and the dependencies' gems.
  def releases(tmp, at: "latest/download")
    dir = File.join(tmp, "releases", at)
    FileUtils.mkdir_p(dir)
    gem = File.join(dir, "wf.gem")
    _, err, st = Open3.capture3(RbConfig.ruby, File.join(RbConfig::CONFIG["bindir"], "gem"), "build", "wf.gemspec",
                                "--output", gem, chdir: ROOT)
    assert st.success?, err
    File.write("#{gem}.sha256", "#{Digest::SHA256.file(gem).hexdigest}  wf.gem\n")
    deps = File.join(tmp, "deps")
    FileUtils.mkdir_p(deps)
    DEPS.each { |n| FileUtils.cp(Dir[File.join(Gem.dir, "cache", "#{n}-[0-9]*.gem")].max, deps) }
    gem
  end

  def env(tmp, extra = {})
    { "HOME" => tmp, "WF_RELEASES" => "file://#{File.join(tmp, "releases")}", "WF_RUBY" => RbConfig.ruby,
      "WF_PREFIX" => File.join(tmp, "share", "wf"), "WF_LINK_DIR" => File.join(tmp, "bin"),
      "WF_GEM_CACHE" => File.join(tmp, "deps"), "PATH" => ENV.fetch("PATH") }.merge(extra)
  end

  # As it runs under curl: the script on stdin.
  def install_sh(env)
    Open3.capture3(env, "sh", stdin_data: File.read(SCRIPT), unsetenv_others: true, chdir: env.fetch("HOME"))
  end

  def test_installs_the_latest_release
    with_tmp do |tmp|
      releases(tmp)
      out, err, st = install_sh(env(tmp))
      assert st.success?, "#{out}\n#{err}"
      assert_includes out, "installed wf #{Wf::VERSION} (release) at #{File.join(tmp, "bin", "wf")}"

      out, err, st = Open3.capture3({ "PATH" => "/usr/bin:/bin", "HOME" => tmp }, File.join(tmp, "bin", "wf"),
                                    "--version", unsetenv_others: true, chdir: tmp)
      assert st.success?, err
      assert_match(/\Awf #{Regexp.escape(Wf::VERSION)} \(release, installed /, out)
    end
  end

  def test_wf_version_names_the_release
    with_tmp do |tmp|
      releases(tmp, at: "download/v#{Wf::VERSION}")
      out, err, st = install_sh(env(tmp, "WF_VERSION" => Wf::VERSION))
      assert st.success?, "#{out}\n#{err}"
      assert_includes out, "installed wf #{Wf::VERSION} (release)"
    end
  end

  def test_a_gem_that_does_not_match_its_sha256_installs_nothing
    with_tmp do |tmp|
      gem = releases(tmp)
      File.write("#{gem}.sha256", "#{"0" * 64}  wf.gem\n")
      _, err, st = install_sh(env(tmp))
      refute st.success?
      assert_includes err, "does not match its sha256"
      refute File.exist?(File.join(tmp, "bin", "wf"))
    end
  end

  def test_a_missing_release_says_where_it_looked
    with_tmp do |tmp|
      FileUtils.mkdir_p(File.join(tmp, "deps"))
      _, err, st = install_sh(env(tmp, "WF_VERSION" => "9.9.9"))
      refute st.success?
      assert_includes err, "download/v9.9.9/wf.gem"
    end
  end

  # A Ruby older than wf needs is refused, with where to get one.
  def test_an_old_ruby_is_refused
    with_tmp do |tmp|
      old = File.join(tmp, "old-ruby")
      File.write(old, "#!/bin/sh\nexit 1\n")
      File.chmod(0o755, old)
      _, err, st = install_sh(env(tmp, "WF_RUBY" => old))
      refute st.success?
      assert_includes err, "wf needs Ruby 3.3 or newer"
      assert_includes err, "brew install kjlape/tap/wf"
    end
  end

  def test_the_script_is_posix_sh
    skip "no shellcheck" unless system("command -v shellcheck >/dev/null 2>&1")
    out, _, st = Open3.capture3("shellcheck", "-s", "sh", SCRIPT)
    assert st.success?, out
  end
end
