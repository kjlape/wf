# frozen_string_literal: true

require "test_helper"

# wf ships skills for coding agents: a stub (wf), onboarding (wf-onboard) and
# how to use wf in a project (wf-run, listed live for the project).
class SkillTest < Minitest::Test
  include WfTestHelpers

  FLOW = <<~RUBY
    script :hi, run: "echo hi"

    workflow :fix do
      step :say, by: :hi
    end

    workflow :update, description: "Update a dependency from a PR", inputs: [:pr, :target] do
      step :say, by: :hi
    end
  RUBY

  def wf(env, *args, cwd: Dir.pwd)
    out = StringIO.new
    err = StringIO.new
    code = Wf::CLI.new(env: env, cwd: cwd, out: out, err: err).call(["skill", *args])
    [code, out.string, err.string]
  end

  # A project directory with a workflow.rb, and an env that trusts it.
  def project(tmp, source: FLOW, trusted: true)
    dir = File.join(tmp, "app")
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "workflow.rb"), source)
    env = { "HOME" => tmp, "XDG_STATE_HOME" => File.join(tmp, "state"), "XDG_CONFIG_HOME" => File.join(tmp, "config") }
    Wf::Trust.from_env(env).trust!(Wf::Loader.digest(source)) if trusted
    [dir, env]
  end

  def installed(tmp, name) = File.join(tmp, ".claude", "skills", name, "SKILL.md")

  def test_bare_skill_is_a_stub_pointing_at_the_two_skills
    code, out, = wf({})
    assert_equal 0, code
    assert out.start_with?("---\nname: wf\ndescription: "), out[0, 80]
    assert_includes out, "wf skill onboard"
    assert_includes out, "wf skill run"
    assert_operator out.lines.size, :<, 25
    refute_includes out, "{{"
  end

  def test_skill_onboard_prints_the_onboarding_skill_for_this_version
    code, out, = wf({}, "onboard")
    assert_equal 0, code
    assert out.start_with?("---\nname: wf-onboard\ndescription: "), out[0, 80]
    assert_includes out, "wf #{Wf::VERSION}"
    refute_includes out, "{{"
    # The contracts a workflow author needs are in it.
    ["wf where", "wf trust", "workflow_repos", "project.base", "inputs[", "require_relative", "WF_BASE_BRANCH",
     "wf done", "exits:", "halt", "entries", "shows:", "fallback:", "worktree base:"].each do |needle|
      assert_includes out, needle
    end
  end

  def test_skill_run_lists_the_projects_workflows_and_their_inputs
    with_tmp do |tmp|
      dir, env = project(tmp)
      code, out, err = wf(env, "run", cwd: dir)
      assert_equal 0, code, err
      assert out.start_with?("---\nname: wf-run\ndescription: "), out[0, 80]
      assert_includes out, "wf #{Wf::VERSION}"
      refute_includes out, "{{"
      assert_includes out, "- `fix`: wf run fix [--background] <request>\n"
      assert_includes out, "- `update` (inputs: pr, target): Update a dependency from a PR. wf run update --input pr=<value> --input target=<value> [--background] <request>\n"
      # The flags and the commands for managing runs, from the usage text.
      ["--background", "--input", "wf resume", "wf answer", "wf reply", "wf ask", "wf agree", "wf clean", "wf where",
       "wf inbox", "wf status"].each do |needle|
        assert_includes out, needle
      end
    end
  end

  def test_skill_run_without_a_workflow_says_so_and_points_at_onboard
    with_tmp do |tmp|
      dir = File.join(tmp, "app")
      FileUtils.mkdir_p(dir)
      env = { "HOME" => tmp, "XDG_STATE_HOME" => File.join(tmp, "state"), "XDG_CONFIG_HOME" => File.join(tmp, "config") }
      code, out, = wf(env, "run", cwd: dir)
      assert_equal 0, code
      assert_includes out, "no workflow"
      assert_includes out, "wf skill onboard"
      refute_includes out, "{{"
    end
  end

  # An agent asked to run a workflow runs it: the refusal is how the owner is
  # asked to trust it. It neither trusts it nor stops to review it first.
  def test_skill_run_with_an_untrusted_workflow_says_to_run_it_anyway_for_the_owner_to_trust
    with_tmp do |tmp|
      dir, env = project(tmp, trusted: false)
      code, out, = wf(env, "run", cwd: dir)
      assert_equal 0, code
      digest = Wf::Loader.digest(FLOW)
      assert_includes out, "not trusted yet (sha256 #{digest})"
      assert_includes out, "run it anyway"
      assert_includes out, "Never run `wf trust` yourself"
      refute_includes out, "Review it, then run"
    end
  end

  def test_the_run_skill_says_an_untrusted_run_is_for_the_owner_to_trust
    with_tmp do |tmp|
      wf({ "HOME" => tmp }, "run", "install")
      text = File.read(installed(tmp, "wf-run"))
      assert_includes text, "run it anyway"
      assert_includes text, "Never run `wf trust` yourself"
    end
  end

  def test_skill_run_with_a_broken_workflow_does_not_crash
    with_tmp do |tmp|
      dir, env = project(tmp, source: "workflow :x\n")
      code, out, = wf(env, "run", cwd: dir)
      assert_equal 0, code
      assert_includes out, "workflow.rb:1"
    end
  end

  def test_install_puts_all_three_where_claude_code_finds_skills
    with_tmp do |tmp|
      code, out, = wf({ "HOME" => tmp }, "install")
      assert_equal 0, code
      assert_equal <<~TEXT, out
        installed wf (wf #{Wf::VERSION}) to ~/.claude/skills/wf
        installed wf-onboard (wf #{Wf::VERSION}) to ~/.claude/skills/wf-onboard
        installed wf-run (wf #{Wf::VERSION}) to ~/.claude/skills/wf-run
      TEXT
      assert_equal wf({}, *[])[1], File.read(installed(tmp, "wf"))
      assert_equal wf({}, "onboard")[1], File.read(installed(tmp, "wf-onboard"))
      assert_equal 0, wf({ "HOME" => tmp }, "install")[0]
    end
  end

  def test_the_installed_run_skill_is_static_and_points_at_the_live_listing
    with_tmp do |tmp|
      wf({ "HOME" => tmp }, "install")
      text = File.read(installed(tmp, "wf-run"))
      assert text.start_with?("---\nname: wf-run\ndescription: ")
      assert_includes text, "wf skill run"
      assert_includes text, "wf run <workflow>"
      refute_includes text, "{{"
      refute_includes text, "Workflows in "
    end
  end

  def test_install_one_skill
    with_tmp do |tmp|
      env = { "HOME" => tmp }
      code, out, = wf(env, "onboard", "install")
      assert_equal 0, code
      assert_equal "installed wf-onboard (wf #{Wf::VERSION}) to ~/.claude/skills/wf-onboard\n", out
      assert File.file?(installed(tmp, "wf-onboard"))
      refute File.exist?(installed(tmp, "wf-run"))
      assert_equal 0, wf(env, "run", "install")[0]
      assert File.file?(installed(tmp, "wf-run"))
      refute File.exist?(installed(tmp, "wf"))
    end
  end

  def test_install_honors_claude_config_dir
    with_tmp do |tmp|
      code, = wf({ "HOME" => tmp, "CLAUDE_CONFIG_DIR" => File.join(tmp, "cc") }, "install")
      assert_equal 0, code
      %w[wf wf-onboard wf-run].each do |name|
        assert File.file?(File.join(tmp, "cc", "skills", name, "SKILL.md"))
      end
    end
  end

  def test_bad_usage_prints_usage_to_stderr
    [%w[frob], %w[onboard frob], %w[run frob], %w[install extra], %w[onboard install extra]].each do |args|
      code, out, err = wf({}, *args)
      assert_equal 64, code, args.inspect
      assert_empty out
      assert_includes err, "usage: wf skill [onboard|run] [install]"
    end
  end
end
