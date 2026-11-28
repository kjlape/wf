# frozen_string_literal: true

require "test_helper"
require "open3"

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
      # This checkout's bin/install, committed or not (bin/ is not packaged).
      FileUtils.cp(File.join(ROOT, "bin", "install"), File.join(src, "bin", "install"))
      skill = Dir[File.join(src, "skill", "**", "*.md")].first
      File.write(skill, "\nlocal change\n", mode: "a")

      install(tmp, root: src)
      assert_match(/\A#!\/bin\/sh\n# wf \S+ \([0-9a-f]{7,}\+dirty\)/, File.read(File.join(tmp, "bin", "wf")))
    end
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
