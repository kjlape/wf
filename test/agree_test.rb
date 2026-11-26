# frozen_string_literal: true

require "test_helper"
require "support/acceptance"

# `wf agree <step> <script>` (cycle hardening-and-promotion 03): a candidate
# script against the recorded decisions of a step, replayed at each one's
# commit in a scratch worktree. No agent, no herdr, and no run changes.
class AgreeTest < Minitest::Test
  include WfTestHelpers

  # Approves a change that touches only docs/, sends back an empty one, and
  # escalates the rest.
  PRECHECK = <<~'RUBY'
    #!/usr/bin/env ruby
    require "json"
    input = JSON.parse($stdin.read)
    File.write(ENV.fetch("AGREE_SAW"), JSON.generate(input) + "\n", mode: "a") if ENV["AGREE_SAW"]
    files = `git diff --name-only #{input["base"]}...#{input["commit"]}`.split("\n")
    if files.empty?
      puts JSON.generate(exit: "changes", text: "nothing was committed")
    elsif files.all? { |f| f.start_with?("docs/") }
      puts JSON.generate(exit: "approve", text: "docs only")
    else
      puts "code changed: #{files.join(", ")}"
      exit 2
    end
  RUBY

  APPROVE_ALL = "#!/bin/sh\necho '{\"exit\":\"approve\",\"text\":\"all good\"}'\n"

  def git(dir, *args)
    out, err, st = Open3.capture3(AcceptanceRun::GIT_ENV, "git", "-C", dir, *args)
    raise err unless st.success?

    out
  end

  def commit(dir, path, text)
    FileUtils.mkdir_p(File.dirname(File.join(dir, path)))
    File.write(File.join(dir, path), text)
    git(dir, "add", "-A")
    git(dir, "commit", "--quiet", "-m", "change #{path}")
    git(dir, "rev-parse", "HEAD").strip
  end

  # One run's log: a review step by the reviewer, optionally with its
  # step.commit and a delivery after it.
  def log(store, run, exit:, text:, head:, commit: nil, base: nil, delivered: nil, step: "review_1")
    a = ->(type, payload, author = "runner") { store.append(run, type: type, author: author, payload: payload) }
    a.("workflow.bound", { "workflow" => "cycle", "digest" => "d" })
    a.("run.started", { "cause" => "start", "request_ref" => store.put_blob("do #{run}") })
    a.("worktree.created", { "path" => "/gone/#{run}", "branch" => "wf/#{run}", "base" => "HEAD", "head" => head })
    entered = a.("step.entered", { "from" => nil, "to" => step, "trigger" => "start", "cause_ref" => "#{run}:1",
                                   "exits" => %w[approve changes blocked], "script" => false })
    a.("step.commit", { "step" => step, "at" => "entered", "commit" => commit, "base" => base }) if commit
    a.("turn.started", { "role" => "reviewer", "turn" => 1, "round" => 0, "prompt_ref" => store.put_blob("p") })
    rep = a.("step.reported", { "step" => step, "exit" => exit, "text_ref" => store.put_blob(text) }, "agent:#{run}/reviewer")
    a.("turn.ended", { "role" => "reviewer", "turn" => 1, "outcome" => "reported" })
    last = rep
    if delivered
      a.("step.entered", { "from" => step, "to" => "deliver_1", "trigger" => exit, "cause_ref" => rep["id"], "script" => true })
      last = a.("step.reported", { "step" => "deliver_1", "exit" => "done",
                                   "text_ref" => store.put_blob("delivered wf/#{run} to master at #{delivered[0, 7]}\n") })
    end
    a.("step.entered", { "from" => last.dig("payload", "step"), "to" => "done", "trigger" => "done", "cause_ref" => last["id"] })
    a.("run.ended", { "cause" => "done", "rc" => 0 })
    entered
  end

  # A repository with master and a log of five recorded reviews:
  #   r-a  approve, docs only, step.commit recorded        -> the script agrees
  #   r-b  changes, a lib/ change, step.commit recorded    -> the script escalates
  #   r-c  approve, docs only, no step.commit, delivered   -> commit from the delivery, base from the reflog
  #   r-d  changes, no step.commit, never delivered        -> skipped: no commit recorded
  #   r-e  approve, step.commit names a commit that is gone -> skipped: commit gone
  def world
    with_tmp do |dir|
      repo = File.join(dir, "repo")
      FileUtils.mkdir_p(repo)
      git(repo, "init", "--quiet", "--initial-branch=master")
      base = commit(repo, "README", "hi\n")
      git(repo, "checkout", "--quiet", "-b", "wf/r-a")
      a = commit(repo, "docs/a.md", "a\n")
      git(repo, "checkout", "--quiet", "-b", "wf/r-b", base)
      b = commit(repo, "lib/b.rb", "b\n")
      git(repo, "checkout", "--quiet", "master")
      git(repo, "checkout", "--quiet", "-b", "wf/r-c")
      c = commit(repo, "docs/c.md", "c\n")
      git(repo, "checkout", "--quiet", "master")
      git(repo, "merge", "--quiet", "--ff-only", "wf/r-c")
      later = commit(repo, "later.md", "later\n") # master moves on after the delivery
      FileUtils.mkdir_p(File.join(repo, "bin"))
      File.write(File.join(repo, "bin", "precheck"), PRECHECK)
      File.write(File.join(repo, "bin", "approve-all"), APPROVE_ALL)
      File.chmod(0o755, File.join(repo, "bin", "precheck"))
      File.chmod(0o755, File.join(repo, "bin", "approve-all"))

      store = Wf::Store.new(File.join(repo, ".wf"), clock: Wf::FakeClock.new)
      log(store, "r-a", exit: "approve", text: "Approve. Docs read well.", head: base, commit: a, base: base)
      log(store, "r-b", exit: "changes", text: "Changes: lib/b.rb has no test.\nmore", head: base, commit: b, base: base)
      log(store, "r-c", exit: "approve", text: "Approve.", head: base, delivered: c)
      log(store, "r-d", exit: "changes", text: "Changes.", head: base)
      log(store, "r-e", exit: "approve", text: "Approve.", head: base, commit: "f" * 40, base: base)
      yield repo, store, { base: base, a: a, b: b, c: c, later: later }
    end
  end

  def agree(repo, *args, env: {})
    out = StringIO.new
    err = StringIO.new
    env = { "PATH" => ENV.fetch("PATH"), "WF_STATE_DIR" => File.join(repo, ".wf") }.merge(env)
    rc = Wf::CLI.new(env: env, cwd: repo, out: out, err: err).call(["agree", *args])
    [rc, out.string, err.string]
  end

  def test_the_report_replays_what_it_can_and_counts_agreements
    world do |repo|
      rc, out, err = agree(repo, "review", "bin/precheck")
      assert_equal "", err
      assert_equal 0, rc, out
      assert_includes out, "replayed 3 of 5 recorded review results (2 skipped: 1 no commit recorded, 1 commit gone)\n"
      assert_match(/decided by the script\s+2\s+agree 2\s+disagree 0\n/, out)
      assert_match(/escalated to reviewer\s+1\n/, out)
      refute_includes out, "disagreements"
    end
  end

  def test_the_script_gets_a_script_steps_input_at_the_recorded_commit
    world do |repo, _store, c|
      saw = File.join(repo, "saw.jsonl")
      agree(repo, "review", "bin/precheck", env: { "AGREE_SAW" => saw })
      inputs = File.readlines(saw).map { |l| JSON.parse(l) }.sort_by { |i| i["run"] }
      assert_equal %w[r-a r-b r-c], inputs.map { |i| i["run"] }
      assert_equal [c[:a], c[:b], c[:c]], inputs.map { |i| i["commit"] }
      # r-c's base is master just before its delivery fast-forwarded it.
      assert_equal [c[:base]] * 3, inputs.map { |i| i["base"] }
      assert_equal %w[review_1 cycle do\ r-a], inputs.first.values_at("step", "workflow", "request")
      refute_equal repo, inputs.first["worktree"], "it runs in a scratch worktree, not the main checkout"
      assert_equal inputs.first["worktree"], inputs.first["cwd"]
    end
  end

  def test_a_disagreement_fails_the_report_until_it_is_accepted
    world do |repo, store|
      before = store.runs.to_h { |r| [r, store.events(r)] }
      rc, out, = agree(repo, "review", "bin/approve-all")
      assert_equal 1, rc
      assert_match(/decided by the script\s+3\s+agree 2\s+disagree 1\n/, out)
      assert_includes out, "disagreements\n"
      assert_match(%r{  r-b  review_1  reviewer: changes  script: approve\n\s+diff: lib/b\.rb \(1 line\)\n}, out)
      assert_includes out, %(reviewer said: "Changes: lib/b.rb has no test."\n)
      assert_includes out, %(accept with: wf agree review bin/approve-all --accept r-b/review_1 "<why>")
      assert_equal before, store.runs.to_h { |r| [r, store.events(r)] }, "the report changed a run"

      rc, out, = agree(repo, "review", "bin/approve-all", "--accept", "r-b/review_1", "tests", "come", "next", "slice")
      assert_equal 0, rc, out
      assert_equal "r-b/review_1  tests come next slice\n", File.read(File.join(repo, "bin", "approve-all.accepted"))
      assert_includes out, "accepted\n  r-b  review_1  reviewer: changes  script: approve  (tests come next slice)\n"
      refute_includes out, "\ndisagreements\n"

      rc, = agree(repo, "review", "bin/approve-all")
      assert_equal 0, rc
    end
  end

  def test_only_a_disagreement_can_be_accepted
    world do |repo|
      rc, _out, err = agree(repo, "review", "bin/precheck", "--accept", "r-a/review_1", "why")
      assert_equal 1, rc
      assert_match(%r{r-a/review_1 is not a disagreement}, err)
      refute File.exist?(File.join(repo, "bin", "precheck.accepted"))
      rc, _out, err = agree(repo, "review", "bin/approve-all", "--accept", "r-b/review_1")
      assert_equal 64, rc
      assert_match(/a reason/, err)
    end
  end

  def test_usage_and_a_missing_script
    world do |repo|
      assert_equal 64, agree(repo).first
      assert_equal 64, agree(repo, "review").first
      rc, _out, err = agree(repo, "review", "bin/nope")
      assert_equal 1, rc
      assert_match(%r{bin/nope}, err)
    end
  end

  def test_the_scratch_worktree_is_removed
    world do |repo|
      agree(repo, "review", "bin/precheck")
      assert_equal 1, git(repo, "worktree", "list", "--porcelain").scan(/^worktree /).size
    end
  end

  # A run that enters the step again (a review that asked for changes, then
  # the one after it) gives each entry its own key: <run>/<step>, then #2, ...
  def test_a_step_entered_twice_in_a_run_has_a_key_for_each_entry
    world do |repo, store, c|
      a = ->(type, payload, author = "runner") { store.append("r-h", type: type, author: author, payload: payload) }
      log(store, "r-h", exit: "changes", text: "Changes.", head: c[:base], commit: c[:a], base: c[:base])
      events = store.events("r-h")
      # Drop r-h's end, so the run enters review_1 again.
      File.write(store.events_path("r-h"), events.reject { |e| %w[step.entered run.ended].include?(e["type"]) && e.dig("payload", "to") != "review_1" }
                                              .map { |e| "#{JSON.generate(e)}\n" }.join)
      rep = store.events("r-h").find { |e| e["type"] == "step.reported" }
      a.("step.entered", { "from" => "review_1", "to" => "review_1", "trigger" => "changes", "cause_ref" => rep["id"],
                           "exits" => %w[approve changes blocked], "script" => false })
      a.("step.commit", { "step" => "review_1", "at" => "entered", "commit" => c[:b], "base" => c[:base] })
      a.("turn.started", { "role" => "reviewer", "turn" => 1, "round" => 0, "prompt_ref" => store.put_blob("p") })
      a.("step.reported", { "step" => "review_1", "exit" => "approve", "text_ref" => store.put_blob("ok") }, "agent:r-h/reviewer")
      a.("turn.ended", { "role" => "reviewer", "turn" => 1, "outcome" => "reported" })
      rc, out, = agree(repo, "review", "bin/approve-all")
      assert_equal 1, rc
      assert_includes out, "  r-h  review_1  reviewer: changes  script: approve\n"
      assert_includes out, "--accept r-b/review_1"
      rc, = agree(repo, "review", "bin/approve-all", "--accept", "r-h/review_1", "first pass")
      assert_equal 1, rc, "r-b still disagrees"
      keys = Wf::Agree.new(store: store, repo: repo, step: "review", script: File.join(repo, "bin", "precheck"))
                      .entries.select { |e| e.run == "r-h" }.map(&:key)
      assert_equal %w[r-h/review_1 r-h/review_1#2], keys
    end
  end

  def test_only_the_named_step_and_its_numbered_copies_count
    world do |repo, store, c|
      log(store, "r-f", exit: "approve", text: "Approve.", head: c[:base], commit: c[:a], base: c[:base], step: "review")
      log(store, "r-g", exit: "approve", text: "ok", head: c[:base], commit: c[:a], base: c[:base], step: "reviewer_notes")
      _rc, out, = agree(repo, "review", "bin/precheck")
      assert_includes out, "replayed 4 of 6 recorded review results"
    end
  end
end
