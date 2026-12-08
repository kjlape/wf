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

  def deliver(*args, subdir: nil, env: {})
    out, err, st = Open3.capture3(GIT_ENV.merge(env), DELIVER, *args, chdir: subdir ? File.join(@wt, subdir) : @wt,
                                                               stdin_data: "{}")
    [st.exitstatus, out + err]
  end

  def master = git(@main, "rev-parse", "master")

  def assert_refused(pattern, *args)
    before = master
    rc, out = deliver(*args)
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

  # Behind is its own outcome: exit 2 like a refusal, told apart by its
  # first line (decision B1).
  def test_a_branch_behind_master_is_reported_as_behind
    repos do
      write(@wt, "app.rb", "v2\n")
      commit(@wt, "change")
      write(@main, "other.rb", "x\n")
      commit(@main, "meanwhile on master")
      before = master
      rc, out = deliver
      assert_equal 2, rc, out
      assert_equal "behind: master moved to #{before[0, 7]} since the branch left it; rebase onto master and test again\n",
                   out
      assert_equal before, master
    end
  end

  # Behind is checked before the gate, so a rebased version meets the gate.
  def test_behind_is_reported_before_the_gate
    repos do
      write(@wt, "bin/test", "changed\n")
      commit(@wt, "change the gate")
      write(@main, "other.rb", "x\n")
      commit(@main, "meanwhile on master")
      rc, out = deliver
      assert_equal 2, rc, out
      assert_match(/\Abehind: /, out)
    end
  end

  def lock_path = File.join(@main, ".git", "wf-deliver.lock")

  def holding_the_lock
    File.open(lock_path, File::RDWR | File::CREAT, 0o644) do |f|
      f.flock(File::LOCK_EX)
      yield f
    end
  end

  def test_a_delivery_waits_for_the_lock
    repos do
      write(@wt, "app.rb", "v2\n")
      commit(@wt, "change")
      before = master
      waiting = holding_the_lock do
        t = Thread.new { deliver(env: { "WF_DELIVER_LOCK_WAIT" => "10" }) }
        # An unblocked delivery finishes in tens of milliseconds, so one still
        # running after this sleep is waiting on the lock. The sleep cannot
        # make the test flake: a slow machine only makes alive? likelier.
        sleep 0.2
        assert t.alive?, "the delivery waits while the lock is held"
        assert_equal before, master
        t
      end
      rc, out = waiting.value
      assert_equal 0, rc, out
      assert_equal git(@wt, "rev-parse", "HEAD"), master
    end
  end

  def test_a_delivery_fails_when_the_lock_stays_held
    repos do
      write(@wt, "app.rb", "v2\n")
      commit(@wt, "change")
      before = master
      rc, out = holding_the_lock { deliver(env: { "WF_DELIVER_LOCK_WAIT" => "0.2" }) }
      assert_equal 1, rc, out
      assert_equal "not delivered: another delivery held the lock for 0.2s\n", out
      assert_equal before, master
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

  # The refusal shows the owner what they would merge: the gate diff.
  def test_a_gate_refusal_shows_the_gate_diff
    repos do
      write(@wt, "app.rb", "v2\n")
      write(@wt, "bin/test", "changed\n")
      commit(@wt, "change bin/test")
      rc, out = deliver
      assert_equal 2, rc, out
      assert_equal "not delivered: the change touches the delivery gate, which only the owner merges: bin/test",
                   out.lines.first.chomp
      assert_includes out, "diff --git a/bin/test b/bin/test"
      assert_includes out, "+changed"
      refute_includes out, "app.rb", "only the gate's files are shown"
    end
  end

  def test_a_long_gate_diff_is_cut_at_200_lines_with_the_full_command
    repos do
      write(@wt, "bin/long", (1..400).map { |i| "line #{i}\n" }.join)
      commit(@wt, "a long gate change")
      rc, out = deliver
      assert_equal 2, rc, out
      assert_includes out, "+line 100\n"
      refute_includes out, "+line 300\n"
      assert_equal 1 + 200 + 1, out.lines.size, out
      assert_match %r{\A\[diff cut at 200 lines; the full diff: git diff master\.\.\.HEAD -- :/workflow\.rb :/bin/\]\z},
                   out.lines.last.chomp
    end
  end

  # --gate: the owner approved the gate change, so only the gate refusal is
  # skipped; every other check still holds.
  def test_gate_flag_delivers_a_gate_change
    repos do
      write(@wt, "bin/test", "changed\n")
      commit(@wt, "change bin/test")
      rc, out = deliver("--gate")
      assert_equal 0, rc, out
      head = git(@wt, "rev-parse", "HEAD")
      assert_equal head, master
      assert_equal "delivered wf/r-1 to master at #{head[0, 7]} (gate change approved by the owner)\n", out
    end
  end

  def test_gate_flag_still_refuses_uncommitted_changes
    repos do
      write(@wt, "bin/test", "changed\n")
      commit(@wt, "change bin/test")
      write(@wt, "bin/test", "changed again, not committed\n")
      assert_refused(/uncommitted changes/, "--gate")
    end
  end

  def test_gate_flag_still_reports_behind
    repos do
      write(@wt, "bin/test", "changed\n")
      commit(@wt, "change bin/test")
      write(@main, "other.rb", "x\n")
      commit(@main, "meanwhile on master")
      before = master
      rc, out = deliver("--gate")
      assert_equal 2, rc, out
      assert_match(/\Abehind: /, out)
      assert_equal before, master
    end
  end

  def test_gate_flag_still_refuses_when_there_is_nothing_to_deliver
    repos { assert_refused(/nothing to deliver/, "--gate") }
  end

  # A changed workflow.rb is not trusted until the owner trusts its digest,
  # the one wf computes (sha256 of the file's bytes), so the line says how.
  def test_gate_flag_names_the_digest_to_trust_when_workflow_rb_changed
    repos do
      source = "workflow(:x) { }\n"
      write(@wt, "workflow.rb", source)
      commit(@wt, "change workflow.rb")
      rc, out = deliver("--gate")
      assert_equal 0, rc, out
      assert_equal "trust it: wf trust #{Wf::Loader.digest(source)}", out.lines[1].chomp
      assert_equal 2, out.lines.size, out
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
