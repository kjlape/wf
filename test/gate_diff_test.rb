# frozen_string_literal: true

require "test_helper"
require "open3"

# bin/gate-diff: the gate diff (workflow.rb and bin/, from the merge base with
# master) of the run's worktree it runs in, for the owner's gate step.
class GateDiffTest < Minitest::Test
  include WfTestHelpers

  GATE_DIFF = File.expand_path("../bin/gate-diff", __dir__)
  GIT_ENV = {
    "GIT_CONFIG_GLOBAL" => "/dev/null", "GIT_CONFIG_NOSYSTEM" => "1",
    "GIT_AUTHOR_NAME" => "wf", "GIT_AUTHOR_EMAIL" => "wf@example.invalid",
    "GIT_COMMITTER_NAME" => "wf", "GIT_COMMITTER_EMAIL" => "wf@example.invalid"
  }.freeze

  def repos
    with_tmp do |tmp|
      @main = File.join(tmp, "main")
      @wt = File.join(tmp, "wt")
      FileUtils.mkdir_p(@main)
      git(@main, "init", "--quiet", "--initial-branch=master")
      write(@main, "app.rb", "v1\n")
      write(@main, "bin/deliver", "old\n")
      write(@main, "lib/x.rb", "x\n")
      commit(@main, "init")
      git(@main, "worktree", "add", "--quiet", "-b", "wf/r-1", @wt)
      yield
    end
  end

  def git(dir, *args)
    out, err, st = Open3.capture3(GIT_ENV, "git", "-C", dir, *args)
    raise "git #{args.join(" ")}: #{err}" unless st.success?

    out.strip
  end

  def write(dir, path, text)
    FileUtils.mkdir_p(File.dirname(File.join(dir, path)))
    File.write(File.join(dir, path), text)
  end

  def commit(dir, message)
    git(dir, "add", "-A")
    git(dir, "commit", "--quiet", "-m", message)
  end

  def gate_diff(subdir: nil)
    out, err, st = Open3.capture3(GIT_ENV, GATE_DIFF, chdir: subdir ? File.join(@wt, subdir) : @wt, stdin_data: "{}")
    [st.exitstatus, out + err]
  end

  def test_prints_the_gate_diff_only
    repos do
      write(@wt, "bin/deliver", "new\n")
      write(@wt, "workflow.rb", "wf\n")
      write(@wt, "app.rb", "v2\n")
      commit(@wt, "change")
      rc, out = gate_diff(subdir: "lib")
      assert_equal 0, rc, out
      assert_includes out, "diff --git a/bin/deliver b/bin/deliver"
      assert_includes out, "+new"
      assert_includes out, "+wf"
      refute_includes out, "app.rb"
      refute_includes out, "\e[", "no color"
    end
  end

  def test_says_no_gate_change_when_there_is_none
    repos do
      write(@wt, "app.rb", "v2\n")
      commit(@wt, "change")
      assert_equal [0, "no gate change\n"], gate_diff
    end
  end

  # From the merge base: master moving on does not show up as a gate change.
  def test_reads_from_the_merge_base
    repos do
      write(@main, "bin/deliver", "master moved\n")
      commit(@main, "master")
      assert_equal [0, "no gate change\n"], gate_diff
    end
  end

  def test_cuts_a_long_diff_at_200_lines
    repos do
      write(@wt, "bin/deliver", (1..300).map { |i| "line #{i}\n" }.join)
      commit(@wt, "long")
      rc, out = gate_diff
      assert_equal 0, rc
      lines = out.lines
      assert_equal 201, lines.size
      assert_equal "[diff cut at 200 lines; the full diff: git diff master...HEAD -- :/workflow.rb :/bin/]\n",
                   lines.last
    end
  end
end
