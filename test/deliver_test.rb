# frozen_string_literal: true

require "test_helper"
require "open3"

# bin/deliver, the dogfood workflow's delivery gate (AUTO-DELIVER.md): run in
# a run's worktree, it fast-forwards master in the main checkout, or refuses
# with exit 2 and leaves everything as it was.
class DeliverTest < Minitest::Test
  include WfTestHelpers

  DELIVER = File.expand_path("../bin/deliver", __dir__)
  GIT_ENV = {
    "GIT_CONFIG_GLOBAL" => "/dev/null", "GIT_CONFIG_NOSYSTEM" => "1",
    "GIT_AUTHOR_NAME" => "wf", "GIT_AUTHOR_EMAIL" => "wf@example.invalid",
    "GIT_COMMITTER_NAME" => "wf", "GIT_COMMITTER_EMAIL" => "wf@example.invalid"
  }.freeze

  # A main checkout on master with one commit, and a run's linked worktree
  # on wf/r-1 from it.
  def repos
    with_tmp do |tmp|
      @main = File.join(tmp, "main")
      @wt = File.join(tmp, "wt")
      FileUtils.mkdir_p(@main)
      git(@main, "init", "--quiet", "--initial-branch=master")
      write(@main, "app.rb", "v1\n")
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

  def deliver(subdir: nil)
    out, err, st = Open3.capture3(GIT_ENV, DELIVER, chdir: subdir ? File.join(@wt, subdir) : @wt, stdin_data: "{}")
    [st.exitstatus, out + err]
  end

  def master = git(@main, "rev-parse", "master")

  def assert_refused(pattern)
    before = master
    rc, out = deliver
    assert_equal 2, rc, out
    assert_match pattern, out
    assert_equal before, master, "a refusal must not move master"
  end

  def test_fast_forwards_master_in_the_main_checkout
    repos do
      write(@wt, "app.rb", "v2\n")
      commit(@wt, "change")
      rc, out = deliver
      assert_equal 0, rc, out
      head = git(@wt, "rev-parse", "HEAD")
      assert_equal head, master
      assert_includes out, "delivered wf/r-1 to master at #{head[0, 7]}"
      assert_equal "v2\n", File.read(File.join(@main, "app.rb")), "the main checkout's files are updated"
      assert_empty git(@main, "status", "--porcelain")
    end
  end

  def test_refuses_uncommitted_changes
    repos do
      write(@wt, "app.rb", "v2\n")
      commit(@wt, "change")
      write(@wt, "app.rb", "v3, not committed\n")
      assert_refused(/uncommitted changes/)
    end
  end

  def test_refuses_when_the_main_checkout_is_not_on_master
    repos do
      write(@wt, "app.rb", "v2\n")
      commit(@wt, "change")
      git(@main, "switch", "--quiet", "-c", "elsewhere")
      assert_refused(/is not on master/)
    end
  end

  def test_refuses_when_there_is_nothing_to_deliver
    repos { assert_refused(/nothing to deliver/) }
  end

  def test_refuses_when_master_has_moved
    repos do
      write(@wt, "app.rb", "v2\n")
      commit(@wt, "change")
      write(@main, "other.rb", "x\n")
      commit(@main, "meanwhile on master")
      assert_refused(/master has moved/)
    end
  end

  def test_refuses_a_change_to_the_gate
    %w[workflow.rb bin/test bin/deliver].each do |path|
      repos do
        write(@wt, "app.rb", "v2\n")
        write(@wt, path, "changed\n")
        commit(@wt, "change #{path}")
        assert_refused(/touches the delivery gate.*#{Regexp.escape(path)}/m)
      end
    end
  end

  # wf runs a script in the repo-relative directory it was invoked from, so
  # the gate paths must be matched from the top of the repo, not the cwd.
  def test_refuses_a_change_to_the_gate_when_run_from_a_subdirectory
    repos do
      write(@wt, "lib/app.rb", "v2\n")
      write(@wt, "bin/test", "changed\n")
      commit(@wt, "change")
      before = master
      rc, out = deliver(subdir: "lib")
      assert_equal 2, rc, out
      assert_match %r{touches the delivery gate.*bin/test}m, out
      assert_equal before, master
    end
  end

  def test_a_merge_the_main_checkout_cannot_take_fails_and_changes_nothing
    repos do
      write(@wt, "app.rb", "v2\n")
      commit(@wt, "change")
      write(@main, "app.rb", "the owner's local edit\n")
      before = master
      rc, out = deliver
      assert_equal 1, rc, out
      assert_equal before, master
      assert_equal "the owner's local edit\n", File.read(File.join(@main, "app.rb"))
    end
  end
end
