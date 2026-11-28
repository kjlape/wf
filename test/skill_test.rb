# frozen_string_literal: true

require "test_helper"

# Decoupling 09: wf ships an onboarding skill for coding agents.
class SkillTest < Minitest::Test
  include WfTestHelpers

  def wf(env, *args)
    out = StringIO.new
    err = StringIO.new
    code = Wf::CLI.new(env: env, out: out, err: err).call(["skill", *args])
    [code, out.string, err.string]
  end

  def test_wf_skill_prints_the_skill_for_this_version
    code, out, = wf({}, *[])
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

  def test_wf_skill_install_puts_it_where_claude_code_finds_skills
    with_tmp do |tmp|
      code, out, = wf({ "HOME" => tmp }, "install")
      assert_equal 0, code
      path = File.join(tmp, ".claude", "skills", "wf-onboard", "SKILL.md")
      assert_equal "installed wf-onboard (wf #{Wf::VERSION}) to ~/.claude/skills/wf-onboard\n", out
      assert_equal wf({}, *[])[1], File.read(path)
      assert_equal 0, wf({ "HOME" => tmp }, "install")[0]
    end
  end

  def test_install_honors_claude_config_dir
    with_tmp do |tmp|
      code, = wf({ "HOME" => tmp, "CLAUDE_CONFIG_DIR" => File.join(tmp, "cc") }, "install")
      assert_equal 0, code
      assert File.file?(File.join(tmp, "cc", "skills", "wf-onboard", "SKILL.md"))
    end
  end

  def test_unknown_subcommand_is_usage
    assert_equal 64, wf({}, "frob")[0]
  end
end
