# frozen_string_literal: true

require "test_helper"

# Inbox hooks 01: `wf hooks` lists each configured hook and where its adapter
# resolved: an absolute path, else PATH, else wf's own adapters/ (P7).
class HooksCommandTest < Minitest::Test
  include WfTestHelpers

  def with_env
    with_tmp do |dir|
      env = { "XDG_CONFIG_HOME" => File.join(dir, "config"), "XDG_STATE_HOME" => File.join(dir, "state"),
              "HOME" => dir, "PATH" => File.join(dir, "bin") }
      yield env, dir
    end
  end

  def config(env, text)
    path = Wf::Config.path(env)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, text)
  end

  def executable(path, mode: 0o755)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, "#!/bin/sh\n")
    File.chmod(mode, path)
    path
  end

  # Runs `wf hooks` through the CLI, with bundled adapters in `bundled`.
  def wf(env, *args, bundled: File.join(env["HOME"], "no-adapters"))
    out = StringIO.new
    err = StringIO.new
    code = Wf::CLI.start(["hooks", *args], env: env, out: out, err: err, hooks_bundled: bundled)
    [code, out.string, err.string]
  end

  def hook(name, adapter) = %([hooks.#{name}]\nadapter = "#{adapter}"\nwhitelist = ["octocat"]\n)

  def test_no_hooks_says_where_to_add_one
    with_env do |env, _|
      code, out, err = wf(env)
      assert_equal 0, code
      assert_equal "", err
      assert_equal <<~TEXT, out
        wf: no hooks configured in ~/config/wf/config.toml
        wf: to add one, see "Inbox hooks" in wf's README
      TEXT
      assert_includes File.read(File.join(Wf::ROOT, "README.md")), "\n## Inbox hooks\n"
    end
  end

  def test_a_hook_resolved_on_path_and_one_not_found
    with_env do |env, dir|
      executable(File.join(dir, "bin", "wf-hook-github"))
      config(env, hook("github", "wf-hook-github") + hook("fizzy-board", "wf-hook-fizzy"))
      code, out, err = wf(env)
      assert_equal 0, code
      assert_equal "", err
      assert_equal <<~TEXT, out
        github       wf-hook-github  ~/bin/wf-hook-github
        fizzy-board  wf-hook-fizzy   adapter not found on PATH
      TEXT
    end
  end

  def test_a_hook_resolved_to_the_bundled_adapters
    with_env do |env, dir|
      bundled = File.join(dir, "adapters")
      found = executable(File.join(bundled, "fizzy", "wf-hook-fizzy"))
      config(env, hook("fizzy", "wf-hook-fizzy"))
      _, out, = wf(env, bundled: bundled)
      assert_equal "fizzy  wf-hook-fizzy  ~/adapters/fizzy/wf-hook-fizzy\n", out

      # The owner's own copy on PATH wins.
      executable(File.join(dir, "bin", "wf-hook-fizzy"))
      _, out, = wf(env, bundled: bundled)
      assert_equal "fizzy  wf-hook-fizzy  ~/bin/wf-hook-fizzy\n", out
      assert_equal found, Wf::Hooks.resolve("wf-hook-fizzy", env.merge("PATH" => ""), bundled: bundled)
    end
  end

  def test_a_config_error_exits_1
    with_env do |env, _|
      config(env, %([hooks.github]\nadapter = "a"\nwhitelist = []\n))
      code, out, err = wf(env)
      assert_equal 1, code
      assert_equal "", out
      assert_match(/\Awf: .*config\.toml:3: whitelist must be a non-empty list of strings\n\z/, err)
    end
  end

  def test_an_unknown_subcommand_is_a_usage_error
    with_env do |env, _|
      code, _, err = wf(env, "frob")
      assert_equal 64, code
      assert_match(/usage:\n  wf hooks /, err)
    end
  end

  def test_resolve
    with_tmp do |dir|
      bundled = File.join(dir, "adapters")
      env = { "PATH" => [File.join(dir, "a"), File.join(dir, "b")].join(File::PATH_SEPARATOR) }
      executable(File.join(dir, "a", "plain"), mode: 0o644)
      second = executable(File.join(dir, "b", "plain"))
      absolute = executable(File.join(dir, "elsewhere", "mine"))
      not_exec = executable(File.join(dir, "elsewhere", "theirs"), mode: 0o644)
      executable(File.join(bundled, "lib", "wf_hook.rb"), mode: 0o644)
      FileUtils.mkdir_p(File.join(dir, "a", "dir-adapter"))

      assert_equal second, Wf::Hooks.resolve("plain", env, bundled: bundled), "first executable on PATH"
      assert_equal absolute, Wf::Hooks.resolve(absolute, env, bundled: bundled)
      assert_nil Wf::Hooks.resolve(not_exec, env, bundled: bundled)
      assert_nil Wf::Hooks.resolve("wf_hook.rb", env, bundled: bundled), "not executable"
      assert_nil Wf::Hooks.resolve("dir-adapter", env, bundled: bundled), "a directory"
      assert_nil Wf::Hooks.resolve("elsewhere/mine", env.merge("PATH" => dir), bundled: bundled), "relative with a slash"
      assert_nil Wf::Hooks.resolve("missing", {}, bundled: File.join(dir, "none"))
    end
  end

  def test_the_real_bundled_dir_is_wfs_own_adapters_and_ships_in_the_gem
    assert_equal File.join(Wf::ROOT, "adapters"), Wf::Hooks::BUNDLED
    files = Dir.chdir(Wf::ROOT) { Gem::Specification.load("wf.gemspec").files }
    assert_includes files, "adapters/PROTOCOL.md"
    assert_includes files, "adapters/lib/wf_hook.rb"
  end
end
