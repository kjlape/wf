# frozen_string_literal: true

require "test_helper"
require "support/acceptance"

# Cycle mvp-closeout 01: `wf clean` runs the cleanup of a run whose runner
# never did, before it removes the worktree.
class CleanupCleanTest < Minitest::Test
  # Appends its stdin to $MARKS, with the directory it ran in; with
  # $MARKS.commit present, it also commits in the worktree.
  TEARDOWN = "#!/bin/sh\ncat >> \"$MARKS\"\necho >> \"$MARKS\"\npwd >> \"$MARKS.pwd\"\n" \
             "[ -f \"$MARKS.commit\" ] && git -c commit.gpgsign=false -c user.name=t -c user.email=t@example.invalid " \
             "commit --quiet --allow-empty -m late\n" \
             "exit $(cat \"$MARKS.rc\" 2>/dev/null || echo 0)\n"
  SOURCE = <<~RUBY
    worktree
    script :teardown, run: "bin/teardown"
    cleanup :teardown

    workflow :fix do
      step :verify, by: :teardown
    end
  RUBY

  def setup
    @tmp = File.realpath(Dir.mktmpdir("wf-cleanup-clean"))
    @repo = File.join(@tmp, "repo")
    FileUtils.mkdir_p(File.join(@repo, "bin"))
    git("init", "--quiet", "--initial-branch=main")
    File.write(File.join(@repo, "bin", "teardown"), TEARDOWN)
    File.chmod(0o755, File.join(@repo, "bin", "teardown"))
    File.write(File.join(@repo, "workflow.rb"), SOURCE)
    git("add", "-A")
    git("commit", "--quiet", "-m", "init")
    @state = File.join(@repo, ".wf")
    File.write(File.join(@repo, ".git", "info", "exclude"), ".wf/\n")
    @marks = File.join(@tmp, "marks")
    @env = { "WF_STATE_DIR" => @state, "XDG_STATE_HOME" => File.join(@tmp, "xdg"), "HOME" => @tmp,
             "PATH" => ENV.fetch("PATH") }
    ENV["MARKS"] = @marks
    @clock = Wf::FakeClock.new
    @store = Wf::Store.new(@state, clock: @clock)
    @trust = Wf::Trust.from_env(@env)
    @trust.trust!(Wf::Loader.digest(SOURCE))
  end

  def teardown
    ENV.delete("MARKS")
    FileUtils.rm_rf(@tmp)
  end

  def git(*args, dir: @repo)
    out, err, st = Open3.capture3(AcceptanceRun::GIT_ENV, "git", "-C", dir, *args)
    raise err unless st.success?

    out
  end

  def append(run, type, payload) = @store.append(run, type: type, author: "runner", payload: payload)

  # A run's log as the runner writes it. cleanup: nil leaves the cleanup
  # unrun, or its cleanup.ended payload. ended: nil leaves the run stale.
  def a_run(run, ended: "done", cleanup: nil, entered: true)
    head = git("rev-parse", "HEAD").strip
    path = File.join(@state, "worktrees", run)
    git("worktree", "add", "--quiet", "-b", "wf/#{run}", path, head)
    digest = @store.put_blob(SOURCE)
    append(run, "workflow.bound", { "workflow" => "fix", "digest" => digest, "cleanup" => "teardown" })
    append(run, "run.started", { "cause" => "start", "dir" => @repo, "request_ref" => @store.put_blob("do it"),
                                 "inputs" => { "pr" => "7" } })
    append(run, "worktree.created", { "path" => path, "branch" => "wf/#{run}", "base" => "main", "head" => head })
    append(run, "script.pinned", { "script" => "teardown",
                                   "files" => [{ "path" => "bin/teardown", "sha256" => Digest::SHA256.hexdigest(TEARDOWN) }] })
    append(run, "step.entered", { "from" => nil, "to" => "verify", "trigger" => "start", "script" => true }) if entered
    append(run, "cleanup.ended", { "script" => "teardown" }.merge(cleanup)) if cleanup
    append(run, "run.ended", { "cause" => ended, "reason" => ("halted" if ended == "blocked"), "rc" => 0 }.compact) if ended
    path
  end

  def clean(*args)
    out = StringIO.new
    err = StringIO.new
    code = Wf::CLI.start(["clean", *args], env: @env, cwd: @repo, out: out, err: err, clock: @clock,
                                           adapter: Wf::Adapters::Fake.new({}, clock: @clock, post: ->(*) { 0 }))
    [code, out.string, err.string]
  end

  def inputs = File.exist?(@marks) ? File.readlines(@marks).reject { |l| l.strip.empty? }.map { |l| JSON.parse(l) } : []
  def cleanups(run) = @store.events(run).select { |e| e["type"] == "cleanup.ended" }.map { |e| e["payload"] }
  def branch?(run) = !git("branch", "--list", "wf/#{run}").strip.empty?

  def test_an_ended_run_without_its_cleanup_runs_it_in_the_worktree_then_cleans
    path = a_run("r-1", ended: "blocked")
    code, out, = clean
    assert_equal 0, code
    assert_equal "r-1: cleaned: ran cleanup teardown, removed worktree #{path}, deleted branch wf/r-1\n", out
    assert_equal "#{path}\n", File.read("#{@marks}.pwd")
    assert_equal [{ "cause" => "blocked", "reason" => "halted" }, "do it", "cleanup", { "pr" => "7" }, path],
                 inputs.first.values_at("ending", "request", "step", "inputs", "worktree")
    assert_equal [true], cleanups("r-1").map { |c| c["ok"] }
    refute Dir.exist?(path)
    assert_empty Wf::Signatures.project(@store.events("r-1")).anomalies
    assert_equal [0, "", ""], clean
    assert_equal 1, inputs.size
  end

  def test_a_run_whose_log_has_its_cleanup_does_not_run_it_again
    path = a_run("r-1", cleanup: { "ok" => true, "rc" => 0 })
    assert_equal [0, "r-1: cleaned: removed worktree #{path}, deleted branch wf/r-1\n"], clean.first(2)
    assert_empty inputs
  end

  def test_a_cleanup_that_fails_now_keeps_the_worktree_and_force_cleans_without_running_it_again
    path = a_run("r-1")
    File.write("#{@marks}.rc", "3")
    code, out, = clean
    assert_equal 1, code
    assert_equal "r-1: left alone: cleanup teardown failed (exit 3; wf show r-1); wf clean --force r-1 cleans it\n", out
    assert Dir.exist?(path)
    assert branch?("r-1")

    code, out, = clean
    assert_equal 0, code
    assert_equal "r-1: left alone: cleanup teardown failed (exit 3; wf show r-1); wf clean --force r-1 cleans it\n", out

    code, out, = clean("--force", "r-1")
    assert_equal 0, code
    assert_match(/\Ar-1: cleaned: removed worktree .*; cleanup teardown failed \(exit 3; wf show r-1\)/, out)
    refute Dir.exist?(path)
    assert_equal 1, inputs.size
  end

  def test_force_cleans_when_the_cleanup_it_runs_fails
    path = a_run("r-1")
    File.write("#{@marks}.rc", "1")
    code, out, = clean("--force", "r-1")
    assert_equal 1, code
    assert_match(/\Ar-1: cleaned: removed worktree .*; cleanup teardown failed \(exit 1; wf show r-1\)/, out)
    refute Dir.exist?(path)
    assert_equal 1, inputs.size
  end

  def test_a_run_that_is_not_safe_to_drop_keeps_its_environment_too
    path = a_run("r-1")
    File.write(File.join(path, "scratch"), "unsaved\n")
    assert_match(/uncommitted changes/, clean[1])
    assert_empty inputs
  end

  # Clean checks that a pushed branch's head is on the remote before the
  # cleanup runs. A commit the cleanup makes is on no remote, so the branch
  # is kept rather than deleted with it.
  def test_a_pushed_branch_that_moves_during_its_cleanup_is_kept
    remote = File.join(@tmp, "remote.git")
    git("init", "--quiet", "--bare", remote)
    git("remote", "add", "origin", remote)
    path = a_run("r-1")
    git("commit", "--quiet", "--allow-empty", "-m", "work", dir: path)
    git("push", "--quiet", "origin", "wf/r-1", dir: path)
    File.write("#{@marks}.commit", "")

    code, out, = clean
    assert_equal 1, code
    assert out.start_with?("r-1: cleaned: ran cleanup teardown, removed worktree #{path}; " \
                           "kept branch wf/r-1: it moved after clean checked it: "), out
    assert branch?("r-1")
    assert_equal "late", git("log", "-1", "--format=%s", "wf/r-1").strip
  end

  def test_dry_run_says_it_would_run_the_cleanup_and_runs_nothing
    path = a_run("r-1")
    before = @store.events("r-1").size
    assert_equal [0, "r-1: would clean: run cleanup teardown, remove worktree #{path}, delete branch wf/r-1\n"],
                 clean("--dry-run").first(2)
    assert_empty inputs
    assert_equal before, @store.events("r-1").size
    assert Dir.exist?(path)
  end

  def test_a_cleanup_wf_may_not_load_is_not_run_and_keeps_the_worktree
    path = a_run("r-1")
    @env["XDG_STATE_HOME"] = File.join(@tmp, "untrusting")
    code, out, = clean
    assert_equal 1, code
    assert_match(/\Ar-1: left alone: cleanup teardown not run \(.*trust.*\); wf clean --force r-1 cleans it$/, out)
    assert Dir.exist?(path)
    assert_empty cleanups("r-1"), "nothing recorded: once trusted, wf clean runs it"
  end

  # Nothing was set up before the first step.
  def test_a_run_that_entered_no_step_has_nothing_to_clean_up
    a_run("r-1", entered: false)
    assert_equal 0, clean.first
    assert_empty inputs
  end

  def test_the_tuis_one_run_clean_runs_it_too
    path = a_run("r-1")
    cli = Wf::CLI.new(env: @env, cwd: @repo, out: StringIO.new, err: StringIO.new, clock: @clock,
                      adapter: Wf::Adapters::Fake.new({}, clock: @clock, post: ->(*) { 0 }))
    stores = Wf::Stores.for(Wf::Project.resolve(cwd: @repo, env: @env), env: @env, clock: @clock)
    assert_equal "r-1: cleaned: ran cleanup teardown, removed worktree #{path}, deleted branch wf/r-1",
                 cli.send(:tui_clean, stores, "r-1")
    assert_equal 1, inputs.size
  end

  def test_an_errored_run_with_a_cleanup_runs_it_once_when_forced
    path = a_run("r-1", ended: "error")
    code, out, = clean
    assert_equal [0, "r-1: left alone: ended in error; wf clean --force r-1 cleans it\n"], [code, out]
    assert_empty inputs

    code, out, = clean("--force", "r-1")
    assert_equal 0, code
    assert out.start_with?("r-1: cleaned: ran cleanup teardown, removed worktree #{path}, deleted branch wf/r-1"), out
    assert_equal({ "cause" => "error" }, inputs.first["ending"])
    clean("--force", "r-1")
    assert_equal 1, inputs.size
  end

  # A runner killed mid-step leaves no run.ended: only --force <run> cleans it.
  def test_a_killed_run_is_cleaned_with_force_which_runs_its_cleanup_once_and_ends_it
    path = a_run("r-1", ended: nil)
    code, out, = clean
    assert_equal [0, "r-1: left alone: stale (no run.ended and no runner holds it); wf clean --force r-1 cleans it\n"],
                 [code, out]
    assert_empty inputs

    code, out, = clean("--force", "r-1")
    assert_equal 0, code
    assert out.start_with?("r-1: cleaned: ran cleanup teardown, removed worktree #{path}, deleted branch wf/r-1, ended the run (abandoned); threw away"), out
    assert_equal({ "cause" => "error", "reason" => "abandoned" }, inputs.first["ending"])
    assert_equal %w[cleanup.started cleanup.ended run.ended], @store.events("r-1").last(3).map { |e| e["type"] }
    clean
    assert_equal 1, inputs.size
  end

  def test_a_killed_run_whose_cleanup_fails_is_still_ended_by_force
    a_run("r-1", ended: nil)
    File.write("#{@marks}.rc", "1")
    code, out, = clean("--force", "r-1")
    assert_equal 1, code
    assert_match(/ended the run \(abandoned\); cleanup teardown failed \(exit 1; wf show r-1\)/, out)
    assert_equal "run.ended", @store.events("r-1").last["type"]
  end

  # Cycle daemon D4: a paused run is not over. It waits for wf daemon resume,
  # so neither wf clean nor --force touches it or runs its cleanup.
  def test_a_paused_run_is_left_alone_with_or_without_force
    path = a_run("r-1", ended: nil)
    append("r-1", "run.paused", { "by" => "owner", "why" => "kernel update", "stop" => "s-0001", "waiting" => nil })
    assert_equal [0, "r-1: left alone: paused (wf daemon resume r-1 carries it on)\n"], clean.first(2)
    assert_equal [1, "r-1: left alone: paused (wf daemon resume r-1 carries it on); " \
                     "--force cleans only an ended or stale run\n"], clean("--force", "r-1").first(2)
    assert_empty inputs
    assert Dir.exist?(path)
    assert branch?("r-1")
    assert_equal "run.paused", @store.events("r-1").last["type"]
  end

  # A stale run the daemon's recovery (or a wf resume) takes after wf clean
  # looked is live by the time clean would remove anything: --force leaves
  # it whole, unended. The lock is held here on its own file description,
  # and live? answers as it did before the resume took it.
  def test_a_stale_run_taken_by_a_resume_after_clean_looked_is_left_alone
    path = a_run("r-1", ended: nil, cleanup: { "ok" => true, "rc" => 0 })
    def @store.live?(_run) = false
    File.open(@store.run_lock_path("r-1"), File::RDWR | File::CREAT) do |lock|
      lock.flock(File::LOCK_EX)
      out = StringIO.new
      code = Wf::Clean.new(store: @store, repo: @repo, adapter: Wf::Adapters::Fake.new({}, clock: @clock, post: ->(*) { 0 }),
                           out: out, err: out).call(force: "r-1")
      assert_equal 1, code
      assert_equal "r-1: left alone: running; --force cleans only an ended or stale run\n", out.string
    end
    assert Dir.exist?(path)
    assert branch?("r-1")
    refute_includes @store.events("r-1").map { |e| e["type"] }, "run.ended"
  end
end
