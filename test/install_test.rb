# frozen_string_literal: true

require "test_helper"
require "open3"
require "digest"

# Decoupling 08: bin/install puts wf on the PATH with its own Ruby, so it
# runs the same in a project with no Ruby and in one that pins another.
class InstallTest < Minitest::Test
  include WfTestHelpers

  ROOT = File.expand_path("..", __dir__)

  def install(tmp, root: ROOT)
    env = { "WF_PREFIX" => File.join(tmp, "share", "wf"), "WF_LINK_DIR" => File.join(tmp, "bin"),
            "HOME" => tmp }
    out, err, st = Open3.capture3(env, RbConfig.ruby, File.join(root, "bin", "install"), "--local", chdir: root)
    assert st.success?, "#{out}\n#{err}"
    out
  end

  # A shell with no Ruby on PATH and a Ruby environment that would break wf.
  def hostile(tmp)
    { "PATH" => "/usr/bin:/bin", "HOME" => tmp, "XDG_STATE_HOME" => File.join(tmp, "state"),
      "RUBYOPT" => "-rnonexistent_gem", "BUNDLE_GEMFILE" => File.join(tmp, "Gemfile"), "GEM_HOME" => "/nope",
      "RUBYLIB" => "/nope" }
  end

  def test_installs_a_wf_that_runs_anywhere_with_its_own_ruby
    with_tmp do |tmp|
      said = install(tmp)
      link = File.join(tmp, "bin", "wf")
      assert File.executable?(link), said
      assert_match(/installed wf #{Regexp.escape(Wf::VERSION)} /, said)

      out, err, st = Open3.capture3(hostile(tmp), link, "--version", unsetenv_others: true, chdir: tmp)
      assert st.success?, err
      assert_match(/\Awf #{Regexp.escape(Wf::VERSION)} \([0-9a-f]{7,}(\+dirty)?, installed /, out)

      project = File.join(tmp, "plain")
      FileUtils.mkdir_p(project)
      out, err, st = Open3.capture3(hostile(tmp), link, "where", unsetenv_others: true, chdir: project)
      assert_equal 1, st.exitstatus, err
      assert_includes out, "project   plain"

      out, err, st = Open3.capture3(hostile(tmp), link, "skill", unsetenv_others: true, chdir: project)
      assert st.success?, err
      assert out.start_with?("---\nname: wf-onboard\n")
    end
  end

  # The shim's own GEM_HOME and the variables it clears are wf's alone: a
  # script wf runs sees the Ruby environment wf was started in, so a
  # project's `rake` still finds the project's gems.
  def test_scripts_get_the_ruby_environment_wf_was_started_in
    with_tmp do |tmp|
      install(tmp)
      project = File.join(tmp, "plain")
      FileUtils.mkdir_p(project)
      src = <<~RUBY
        script :look, run: "env > #{File.join(tmp, "seen")}"

        workflow :fix do
          step :look, by: :look
        end
      RUBY
      File.write(File.join(project, "workflow.rb"), src)
      # A herdr that says a server is running; a script-only run opens no tab.
      herdr = File.join(tmp, "herdr")
      File.write(herdr, "#!/bin/sh\necho '{\"server\":{\"running\":true,\"compatible\":true}}'\n")
      File.chmod(0o755, herdr)
      env = hostile(tmp).merge("HERDR_BIN_PATH" => herdr, "HERDR_ENV" => "1", "HERDR_WORKSPACE_ID" => "w1")
      Wf::Trust.from_env(env).trust!(Wf::Loader.digest(src))

      _, err, st = Open3.capture3(env, File.join(tmp, "bin", "wf"), "run", "fix", "x",
                                  unsetenv_others: true, chdir: project)
      assert st.success?, err
      seen = File.read(File.join(tmp, "seen")).lines.map(&:chomp)
      %w[GEM_HOME RUBYOPT RUBYLIB BUNDLE_GEMFILE].each do |k|
        assert_includes seen, "#{k}=#{env.fetch(k)}"
      end
      refute(seen.any? { |l| l.start_with?("GEM_PATH=", "WF_OUTER_", "WF_SHIM") }, seen.join("\n"))
    end
  end

  def test_agents_get_the_installed_wf_on_their_path
    with_tmp do |tmp|
      install(tmp)
      shim = File.realpath(File.join(tmp, "bin", "wf"))
      body = File.read(shim)
      assert_includes body, "export WF_BIN_DIR=#{File.dirname(shim)}"
      assert_includes body, RbConfig.ruby
    end
  end

  # The gem packages skill/, so a change there makes the build +dirty too.
  def test_a_changed_skill_makes_the_build_dirty
    with_tmp do |tmp|
      src = File.join(tmp, "src")
      _, err, st = Open3.capture3("git", "clone", "--quiet", ROOT, src)
      assert st.success?, err
      # This checkout's installer, committed or not: bin/ is not packaged, and
      # lib/wf/install.rb, the same as the clone's once committed, adds nothing dirty.
      FileUtils.cp(File.join(ROOT, "bin", "install"), File.join(src, "bin", "install"))
      FileUtils.cp(File.join(ROOT, "lib", "wf", "install.rb"), File.join(src, "lib", "wf", "install.rb"))
      skill = Dir[File.join(src, "skill", "**", "*.md")].first
      File.write(skill, "\nlocal change\n", mode: "a")

      install(tmp, root: src)
      assert_match(/\A#!\/bin\/sh\n# wf \S+ \([0-9a-f]{7,}\+dirty\)/, File.read(File.join(tmp, "bin", "wf")))
    end
  end

  # A release is a built wf.gem and the source it came from, with no .git
  # and maybe no git at all: bin/install-gem installs the gem as it is and
  # labels the build as it is told.
  def test_installs_a_built_gem_without_git
    with_tmp do |tmp|
      src = File.join(tmp, "src")
      FileUtils.mkdir_p(src)
      %w[lib exe skill bin wf.gemspec].each { |f| FileUtils.cp_r(File.join(ROOT, f), src) }
      _, err, st = Open3.capture3(RbConfig.ruby, File.join(RbConfig::CONFIG["bindir"], "gem"), "build", "wf.gemspec",
                                  "--output", File.join(tmp, "wf.gem"), chdir: src)
      assert st.success?, err
      # A git that fails, ahead of the real one.
      nogit = File.join(tmp, "nogit")
      FileUtils.mkdir_p(nogit)
      File.write(File.join(nogit, "git"), "#!/bin/sh\necho 'git was run' >&2\nexit 1\n")
      File.chmod(0o755, File.join(nogit, "git"))
      env = { "PATH" => "#{nogit}:#{ENV.fetch("PATH")}", "HOME" => tmp, "WF_PREFIX" => File.join(tmp, "share", "wf"),
              "WF_LINK_DIR" => File.join(tmp, "bin") }

      said, err, st = Open3.capture3(env, RbConfig.ruby, File.join(src, "bin", "install-gem"),
                                     File.join(tmp, "wf.gem"), "--build", "v9", "--local",
                                     unsetenv_others: true, chdir: tmp)
      assert st.success?, "#{said}\n#{err}"
      assert_match(/installed wf #{Regexp.escape(Wf::VERSION)} \(v9\)/, said)
      assert File.directory?(File.join(tmp, "share", "wf", "versions", "#{Wf::VERSION}-v9")), said

      out, err, st = Open3.capture3(hostile(tmp), File.join(tmp, "bin", "wf"), "--version",
                                    unsetenv_others: true, chdir: tmp)
      assert st.success?, err
      assert_match(/\Awf #{Regexp.escape(Wf::VERSION)} \(v9, installed /, out)
    end
  end

  # An installed wf updates itself from a releases page laid out as GitHub's
  # (latest/download/wf.gem and its .sha256), here file://, offline from
  # its own gem cache, and the older version stays to go back to.
  def test_an_installed_wf_updates_itself_to_the_latest_release
    with_tmp do |tmp|
      install(tmp)
      src = File.join(tmp, "src")
      FileUtils.mkdir_p(src)
      %w[lib exe skill wf.gemspec].each { |f| FileUtils.cp_r(File.join(ROOT, f), src) }
      wf_rb = File.join(src, "lib", "wf.rb")
      File.write(wf_rb, File.read(wf_rb).sub(/VERSION = "[^"]+"/, 'VERSION = "9.9.9"'))
      latest = File.join(tmp, "releases", "latest", "download")
      FileUtils.mkdir_p(latest)
      gem = File.join(latest, "wf.gem")
      _, err, st = Open3.capture3(RbConfig.ruby, File.join(RbConfig::CONFIG["bindir"], "gem"), "build", "wf.gemspec",
                                  "--output", gem, chdir: src)
      assert st.success?, err
      File.write("#{gem}.sha256", "#{Digest::SHA256.file(gem).hexdigest}  wf.gem\n")

      env = hostile(tmp).merge("WF_RELEASES" => "file://#{File.join(tmp, "releases")}")
      out, err, st = Open3.capture3(env, File.join(tmp, "bin", "wf"), "self-update", unsetenv_others: true, chdir: tmp)
      assert st.success?, "#{out}\n#{err}"
      assert_match(/installed wf 9\.9\.9 \(release\)/, out)
      assert_includes out, "was wf #{Wf::VERSION}"

      out, err, st = Open3.capture3(hostile(tmp), File.join(tmp, "bin", "wf"), "--version",
                                    unsetenv_others: true, chdir: tmp)
      assert st.success?, err
      assert_match(/\Awf 9\.9\.9 \(release, installed /, out)
      versions = Dir.children(File.join(tmp, "share", "wf", "versions"))
      assert_equal 2, versions.size, versions.inspect

      out, _, st = Open3.capture3(env, File.join(tmp, "bin", "wf"), "self-update", unsetenv_others: true, chdir: tmp)
      assert st.success?
      assert_equal "wf 9.9.9 is the latest release; nothing to do\n", out
    end
  end

  # What the Homebrew formula does: the dependencies from the gems it
  # fetched (--cache), the Ruby it names (--ruby), labelled homebrew; and
  # that wf then leaves updates to brew.
  def test_installs_as_the_homebrew_formula_does
    with_tmp do |tmp|
      gem = File.join(tmp, "wf.gem")
      _, err, st = Open3.capture3(RbConfig.ruby, File.join(RbConfig::CONFIG["bindir"], "gem"), "build", "wf.gemspec",
                                  "--output", gem, chdir: ROOT)
      assert st.success?, err
      gems = File.join(tmp, "vendor")
      FileUtils.mkdir_p(gems)
      cache = File.join(Gem.dir, "cache")
      %w[tty-cursor tty-reader tty-screen wisper].each do |name|
        FileUtils.cp(Dir[File.join(cache, "#{name}-[0-9]*.gem")].max, gems)
      end
      env = { "WF_PREFIX" => File.join(tmp, "libexec"), "WF_LINK_DIR" => File.join(tmp, "bin"), "HOME" => tmp }

      said, err, st = Open3.capture3(env, RbConfig.ruby, File.join(ROOT, "bin", "install-gem"), gem,
                                     "--build", "homebrew", "--local", "--cache", gems, "--ruby", RbConfig.ruby,
                                     chdir: tmp)
      assert st.success?, "#{said}\n#{err}"
      shim = File.read(File.join(tmp, "libexec", "bin", "wf"))
      assert_includes shim, "exec #{RbConfig.ruby} "

      out, err, st = Open3.capture3(hostile(tmp), File.join(tmp, "bin", "wf"), "--version",
                                    unsetenv_others: true, chdir: tmp)
      assert st.success?, err
      assert_match(/\Awf #{Regexp.escape(Wf::VERSION)} \(homebrew, installed /, out)

      _, err, st = Open3.capture3(hostile(tmp), File.join(tmp, "bin", "wf"), "self-update",
                                  unsetenv_others: true, chdir: tmp)
      assert_equal 1, st.exitstatus
      assert_includes err, "brew upgrade wf"
    end
  end

  def test_install_gem_says_how_to_use_it
    _, err, st = Open3.capture3(RbConfig.ruby, File.join(ROOT, "bin", "install-gem"))
    assert_equal 64, st.exitstatus
    assert_includes err, "usage: bin/install-gem <wf.gem>"
  end

  def test_the_version_from_a_checkout_says_so
    out = StringIO.new
    Wf::CLI.new(env: {}, out: out).call(["--version"])
    assert_match(/\Awf #{Regexp.escape(Wf::VERSION)} \(checkout #{Regexp.escape(ROOT)}/, out.string)
  end

  def test_bin_dir_is_the_installed_one_when_the_shim_says_so
    cli = Wf::CLI.new(env: { "WF_BIN_DIR" => "/opt/wf/bin" })
    assert_equal "/opt/wf/bin", cli.send(:bin_dir)
    assert_equal Wf::CLI::BIN_DIR, Wf::CLI.new(env: {}).send(:bin_dir)
  end
end
