# frozen_string_literal: true

require "test_helper"
require "support/acceptance"

# `wf clean`: removes ended runs' worktrees, branches and tabs when their
# work is already on the base branch (decision C), and nothing else.
class CleanTest < Minitest::Test
  def setup
    @tmp = File.realpath(Dir.mktmpdir("wf-clean"))
    @repo = File.join(@tmp, "repo")
    FileUtils.mkdir_p(@repo)
    git("init", "--quiet", "--initial-branch=main")
    File.write(File.join(@repo, "README"), "hi\n")
    git("add", "-A")
    git("commit", "--quiet", "-m", "init")
    @state = File.join(@repo, ".wf")
    File.write(File.join(@repo, ".git", "info", "exclude"), ".wf/\n")
    @env = { "WF_STATE_DIR" => @state }
    @clock = Wf::FakeClock.new
    @store = Wf::Store.new(@state, clock: @clock)
    @tab = 0
    @tabs = { "open_tabs" => [] }
  end

  def teardown = FileUtils.rm_rf(@tmp)

  def git(*args, dir: @repo)
    out, err, st = Open3.capture3(AcceptanceRun::GIT_ENV, "git", "-C", dir, *args)
    raise err unless st.success?

    out
  end

  def adapter
    @adapter ||= Wf::Adapters::Fake.new(@tabs, clock: @clock, post: ->(*) { 0 })
  end

  def append(run, type, payload) = @store.append(run, type: type, author: "runner", payload: payload)

  # A run with a worktree on wf/<run> from main, two tabs, and optionally a
  # commit on its branch. ended: nil leaves it running.
  def a_run(run, ended: "done", commit: true, tabs: 2)
    head = git("rev-parse", "HEAD").strip
    path = File.join(@state, "worktrees", run)
    git("worktree", "add", "--quiet", "-b", "wf/#{run}", path, head)
    append(run, "workflow.bound", { "workflow" => "fix", "digest" => "d" })
    append(run, "run.started", { "cause" => "start" })
    append(run, "worktree.created", { "path" => path, "branch" => "wf/#{run}", "base" => "main", "head" => head })
    tabs.times do |i|
      @tab += 1
      @tabs["open_tabs"] << "t#{@tab}"
      append(run, "session.opened", { "role" => "role#{i}", "tab_id" => "t#{@tab}", "pane_id" => "p#{@tab}" })
    end
    if commit
      File.write(File.join(path, "#{run}.txt"), "work\n")
      git("add", "-A", dir: path)
      git("commit", "--quiet", "-m", "work on #{run}", dir: path)
    end
    append(run, "run.ended", { "cause" => ended, "rc" => ended == "done" ? 0 : 1 }) if ended
    path
  end

  def deliver(run) = git("merge", "--quiet", "--ff-only", "wf/#{run}")

  def clean(*args)
    out = StringIO.new
    err = StringIO.new
    code = Wf::CLI.start(["clean", *args], env: @env, cwd: @repo, out: out, err: err, clock: @clock, adapter: adapter)
    [code, out.string, err.string]
  end

  def branch?(run) = !git("branch", "--list", "wf/#{run}").strip.empty?
  def open_tabs = %w[t1 t2 t3 t4 t5 t6].select { |t| adapter.window_exists?(Wf::Adapter::Handle.new(t)) }

  def test_a_delivered_run_is_cleaned_and_a_second_clean_is_quiet
    path = a_run("r-1")
    deliver("r-1")
    code, out, = clean
    assert_equal 0, code
    assert_equal "r-1: cleaned: removed worktree #{path}, deleted branch wf/r-1, closed 2 tabs\n", out
    refute Dir.exist?(path)
    refute branch?("r-1")
    assert_empty open_tabs
    assert File.exist?(@store.events_path("r-1")), "the log is kept"

    assert_equal [0, "", ""], clean
  end

  def test_an_unmerged_run_is_left_alone_and_force_drops_it
    path = a_run("r-1", ended: "blocked")
    sha = git("rev-parse", "--short", "wf/r-1").strip
    code, out, = clean
    assert_equal 0, code
    assert_equal "r-1: left alone: wf/r-1 has 1 commit not on main (wf clean --force r-1 drops it)\n", out
    assert Dir.exist?(path)
    assert branch?("r-1")
    assert_equal %w[t1 t2], open_tabs

    code, out, = clean("--force", "r-1")
    assert_equal 0, code
    assert_equal "r-1: cleaned: removed worktree #{path}, deleted branch wf/r-1, closed 2 tabs; " \
                 "threw away wf/r-1 at #{sha} (1 commit past main; recover with: git branch wf/r-1 #{sha})\n", out
    refute Dir.exist?(path)
    refute branch?("r-1")
    assert_empty open_tabs
  end

  # A run that ended in error (a Ctrl-C, an exception) has a run.ended, so it
  # is ended, not stale. wf clean leaves it alone even when it would lose
  # nothing, since the owner may still want it back; --force abandons it.
  def test_a_run_that_ended_in_error_is_kept_until_forced
    path = a_run("r-1", ended: nil)
    append("r-1", "run.ended", { "cause" => "error", "reason" => "interrupted", "rc" => 130 })
    sha = git("rev-parse", "--short", "wf/r-1").strip
    code, out, = clean
    assert_equal 0, code
    assert_equal "r-1: left alone: ended in error (interrupted); wf clean --force r-1 cleans it\n", out
    assert Dir.exist?(path)
    assert_equal "r-1: would clean: remove worktree #{path}, delete branch wf/r-1, close 2 tabs\n",
                 clean("--dry-run", "--force", "r-1")[1]

    a_run("r-2", ended: "error", commit: false)
    assert_includes clean[1], "r-2: left alone: ended in error; wf clean --force r-2 cleans it\n"

    code, out, = clean("--force", "r-1")
    assert_equal 0, code
    assert_equal "r-1: cleaned: removed worktree #{path}, deleted branch wf/r-1, closed 2 tabs; " \
                 "threw away wf/r-1 at #{sha} (1 commit past main; recover with: git branch wf/r-1 #{sha})\n", out
    refute branch?("r-1")
    refute_includes clean[1], "r-1:", "an errored run with nothing left is quiet"
  end

  def test_uncommitted_changes_keep_a_merged_run
    path = a_run("r-1")
    deliver("r-1")
    File.write(File.join(path, "scratch"), "unsaved\n")
    code, out, = clean
    assert_equal 0, code
    assert_equal "r-1: left alone: uncommitted changes in #{path} (wf clean --force r-1 drops them)\n", out
    assert Dir.exist?(path)
    assert branch?("r-1")
  end

  def test_the_live_run_is_never_touched_and_a_stale_one_only_with_force
    stale = a_run("r-1", ended: nil, commit: false)
    live = a_run("r-2", ended: nil, commit: false)
    @store.hold_run("r-2") do
      code, out, = clean
      assert_equal 0, code
      assert_equal "r-1: left alone: stale (no run.ended and no runner holds it); wf clean --force r-1 cleans it\n" \
                   "r-2: left alone: running\n", out
      assert_equal [1, "r-2: left alone: running; --force cleans only an ended or stale run\n"],
                   clean("--force", "r-2").first(2)
      code, out, = clean("--force", "r-1")
      assert_equal 0, code
      assert_match(/\Ar-1: cleaned: removed worktree #{stale}, deleted branch wf\/r-1, closed 2 tabs, ended the run \(abandoned\); threw away/, out)
    end
    assert_equal({ "cause" => "error", "reason" => "abandoned", "rc" => 1 }, @store.events("r-1").last["payload"])
    refute Dir.exist?(stale)
    assert Dir.exist?(live)
    assert branch?("r-2")
    assert_equal %w[t3 t4], open_tabs
  end

  # Parallel runs: another run being live does not keep an ended run.
  def test_with_one_live_and_one_ended_run_only_the_ended_one_is_cleaned
    ended = a_run("r-1")
    deliver("r-1")
    live = a_run("r-2", ended: nil, commit: false)
    @store.hold_run("r-2") do
      code, out, = clean
      assert_equal 0, code
      assert_equal "r-1: cleaned: removed worktree #{ended}, deleted branch wf/r-1, closed 2 tabs\n" \
                   "r-2: left alone: running\n", out
    end
    refute Dir.exist?(ended)
    refute branch?("r-1")
    assert Dir.exist?(live)
    assert branch?("r-2")
    assert_equal %w[t3 t4], open_tabs
  end

  # The runner appends run.ended before it releases the lock, so an ended log
  # can still be the live run's.
  def test_an_ended_run_the_lock_still_names_is_left_alone
    path = a_run("r-1")
    deliver("r-1")
    @store.hold_run("r-1") do
      assert_equal [0, "r-1: left alone: running\n"], clean.first(2)
      assert_equal [1, "r-1: left alone: running; --force cleans only an ended or stale run\n"], clean("--force", "r-1").first(2)
    end
    assert Dir.exist?(path)
    assert branch?("r-1")
    assert_equal %w[t1 t2], open_tabs
  end

  # With herdr down, a run whose worktree and branch are already gone has
  # nothing wf clean could do, so a second clean stays quiet.
  def test_herdr_failing_keeps_a_second_clean_quiet
    a_run("r-1")
    deliver("r-1")
    assert_equal 0, clean.first
    @tabs["unreachable"] = true
    assert_equal [0, "", ""], clean
  end

  def test_dry_run_prints_the_same_lines_and_changes_nothing
    path = a_run("r-1")
    deliver("r-1")
    a_run("r-2", ended: "blocked")
    code, out, = clean("--dry-run")
    assert_equal 0, code
    assert_equal "r-1: would clean: remove worktree #{path}, delete branch wf/r-1, close 2 tabs\n" \
                 "r-2: left alone: wf/r-2 has 1 commit not on main (wf clean --force r-2 drops it)\n", out
    assert Dir.exist?(path)
    assert branch?("r-1")
    assert_equal %w[t1 t2 t3 t4], open_tabs
  end

  def test_herdr_failing_still_cleans_git_and_exits_1
    path = a_run("r-1")
    deliver("r-1")
    @tabs["unreachable"] = true
    code, out, = clean
    assert_equal 1, code
    assert_equal "r-1: cleaned: removed worktree #{path}, deleted branch wf/r-1; " \
                 "tabs left open (fake adapter: unreachable)\n", out
    refute Dir.exist?(path)
    refute branch?("r-1")
  end

  def test_a_run_without_a_worktree_closes_only_its_tabs
    append("r-1", "workflow.bound", { "workflow" => "fix", "digest" => "d" })
    append("r-1", "session.opened", { "role" => "dev", "tab_id" => "t1", "pane_id" => "p1" })
    append("r-1", "run.ended", { "cause" => "done", "rc" => 0 })
    @tabs["open_tabs"] << "t1"
    assert_equal [0, "r-1: cleaned: closed 1 tab\n", ""], clean
    assert_empty open_tabs
  end

  # Cycle multiplexers 02: windows recorded as tab_id (before the cycle) and
  # as window_id are both found, and each is closed by a handle naming its
  # run, for an adapter that checks its tag (D25).
  def test_windows_recorded_old_style_and_new_style_are_both_closed_with_their_run
    append("r-1", "workflow.bound", { "workflow" => "fix", "digest" => "d", "mux" => { "kind" => "herdr" } })
    append("r-1", "session.opened", { "role" => "dev", "tab_id" => "t1", "pane_id" => "p1" })
    append("r-1", "session.opened", { "role" => "reviewer", "mux" => "herdr", "window_id" => "t2", "pane_id" => "p2" })
    append("r-1", "run.ended", { "cause" => "done", "rc" => 0 })
    @tabs["open_tabs"].push("t1", "t2")
    closed = []
    adapter.define_singleton_method(:close) { |handle| closed << handle.to_a && super(handle) }
    assert_equal [0, "r-1: cleaned: closed 2 tabs\n", ""], clean
    assert_empty open_tabs
    assert_equal [["t1", nil, "r-1"], ["t2", nil, "r-1"]], closed
  end

  def test_the_old_fixture_log_cleans_as_before
    store = Wf::Store.new(WfTestHelpers::OLD_HERDR_LOG, clock: @clock)
    @tabs["open_tabs"].push("fake-tab-1", "fake-tab-2")
    @store = Wf::Store.new(File.join(@tmp, "old"), clock: @clock)
    FileUtils.cp_r(store.root, @store.root)
    assert_equal "r-old-done: cleaned: closed 2 tabs",
                 Wf::Clean.line(store: @store, repo: @repo, adapter: adapter, run: "r-old-done")
    refute adapter.window_exists?(Wf::Adapter::Handle.new("fake-tab-1"))
  end

  # tui-v2 03: one named run, never --force, for the TUI's c. Same lines as wf clean.
  def one(run) = Wf::Clean.line(store: @store, repo: @repo, adapter: adapter, run: run)

  def test_one_run_cleans_an_ended_merged_run_and_only_that_one
    path = a_run("r-1")
    deliver("r-1")
    other = a_run("r-2")
    deliver("r-2")
    assert_equal "r-1: cleaned: removed worktree #{path}, deleted branch wf/r-1, closed 2 tabs", one("r-1")
    refute Dir.exist?(path)
    assert Dir.exist?(other), "only the named run is cleaned"
    assert_equal "r-1: nothing to clean", one("r-1")
  end

  def test_one_run_leaves_alone_a_running_one_and_one_with_uncommitted_changes
    a_run("r-1", ended: nil, commit: false)
    dirty = a_run("r-2")
    deliver("r-2")
    File.write(File.join(dirty, "scratch"), "unsaved\n")
    unmerged = a_run("r-3", ended: "blocked")
    @store.hold_run("r-1") do
      assert_equal "r-1: left alone: running", one("r-1")
    end
    assert_equal "r-2: left alone: uncommitted changes in #{dirty} (wf clean --force r-2 drops them)", one("r-2")
    assert_equal "r-3: left alone: wf/r-3 has 1 commit not on main (wf clean --force r-3 drops it)", one("r-3")
    assert Dir.exist?(dirty)
    assert Dir.exist?(unmerged)
    assert_equal "wf: no run r-9 in #{@store.root}", one("r-9")
  end

  def test_one_run_prints_what_wf_clean_prints_for_it
    a_run("r-1", ended: "blocked")
    _, out, = clean
    assert_equal out.chomp, one("r-1")
  end

  def test_usage_errors
    assert_equal 64, clean("--bogus").first
    assert_equal 64, clean("--force").first
    assert_equal 1, clean("--force", "r-9").first
    assert_includes Wf::CLI::USAGE, "wf clean [--dry-run] | wf clean --force <run>"
  end
end
