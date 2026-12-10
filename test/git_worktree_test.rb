# frozen_string_literal: true

require "test_helper"
require "support/acceptance"

# The git module and the runner's use of it, beyond AT-4.
class GitWorktreeTest < Minitest::Test
  include WfTestHelpers

  WORKTREE_HELLO = "worktree\n#{HELLO}"

  def repo(dir)
    run_git(dir, "init", "--quiet", "--initial-branch=main")
    File.write(File.join(dir, "README"), "hi\n")
    FileUtils.mkdir_p(File.join(dir, "app", "ui"))
    File.write(File.join(dir, "app", "ui", "x"), "x\n")
    run_git(dir, "add", "-A")
    run_git(dir, "commit", "--quiet", "-m", "init")
    run_git(dir, "rev-parse", "HEAD").strip
  end

  def run_git(dir, *args)
    out, err, st = Open3.capture3(AcceptanceRun::GIT_ENV, "git", "-C", dir, *args)
    raise err unless st.success?

    out
  end

  def runner(dir, source, invocation_dir: dir, script: nil)
    definition, trust = trusted_definition(dir, source)
    clock = Wf::FakeClock.new
    store = Wf::Store.new(File.join(dir, ".wf"), clock: clock)
    post = lambda do |env, exit_name, text|
      Wf::WritePath.new(env: env, clock: clock)
                   .call(["step.reported", "exit=#{exit_name}", text], out: StringIO.new, err: StringIO.new)
    end
    adapter = Wf::Adapters::Fake.new(script || { "on_prompt" => [[{ "post" => { "exit" => "done", "text" => "ok" } }]] },
                                     clock: clock, post: post)
    r = Wf::Runner.new(store: store, definition: definition, workflow: definition.workflow(:fix), adapter: adapter,
                       clock: clock, invocation_dir: invocation_dir,
                       wf_bin_dir: "/wf", env: {}, log: StringIO.new)
    [r, store, adapter]
  end

  def test_git_module
    with_tmp do |dir|
      sha = repo(dir)
      assert_equal dir, Wf::Git.toplevel(File.join(dir, "app"))
      assert_equal sha, Wf::Git.resolve(dir, "HEAD")
      assert_raises(Wf::Git::Error) { Wf::Git.resolve(dir, "no-such-branch") }
      path = Wf::Git.add_worktree(dir, path: File.join(dir, "wt"), branch: "wf/x", sha: sha)
      assert File.exist?(File.join(path, "README"))
      err = assert_raises(Wf::Git::Error) { Wf::Git.add_worktree(dir, path: File.join(dir, "wt2"), branch: "wf/x", sha: sha) }
      assert_match(/could not create worktree/, err.message)
    end
    with_tmp { |dir| assert_nil Wf::Git.toplevel(dir) }
  end

  def test_dsl_worktree
    d = Wf::DSL.load(%(worktree base: "main"\n#{HELLO}), path: "workflow.rb", digest: "d")
    assert_equal "main", d.worktree.base
    assert_nil Wf::DSL.load(HELLO, path: "workflow.rb", digest: "d").worktree
    err = assert_raises(Wf::DSL::Error) { Wf::DSL.load(%(worktree branch: "x"\n#{HELLO}), path: "workflow.rb", digest: "d") }
    assert_match(/\Aworkflow\.rb:1: worktree: unknown option :branch/, err.message)
  end

  def test_outside_a_repository_refuses_before_any_event
    with_tmp do |dir|
      r, store, = runner(dir, WORKTREE_HELLO)
      err = assert_raises(Wf::Runner::Error) { r.start("x", run: "r-0001") }
      assert_match(/worktree needs a git repository/, err.message)
      assert_empty store.runs
    end
  end

  def test_a_bad_base_refuses_before_any_event
    with_tmp do |dir|
      repo(dir)
      r, store, = runner(dir, %(worktree base: "nope"\n#{HELLO}))
      assert_raises(Wf::Git::Error) { r.start("x", run: "r-0001") }
      assert_empty store.runs
    end
  end

  def test_invoked_from_a_subdirectory_the_agent_starts_in_the_same_subdirectory
    with_tmp do |dir|
      repo(dir)
      r, store, adapter = runner(dir, WORKTREE_HELLO, invocation_dir: File.join(dir, "app", "ui"))
      assert_equal 0, (store.claim_run(Wf::SequenceIds.new(["r-0001"])) { |id| r.start("x", run: id) })
      wt = File.join(dir, ".wf", "worktrees", "r-0001")
      assert_equal File.join(wt, "app", "ui"), adapter.launches.first[:cwd]
      assert_equal wt, adapter.launches.first[:env]["WF_WORKTREE"]
      assert_equal "wf/r-0001", run_git(dir, "-C", wt, "branch", "--show-current").strip
      refute_includes run_git(dir, "status", "--porcelain"), ".wf", "the worktree shows up in the main checkout"
      assert_equal %w[workflow.bound run.started worktree.created step.entered], store.events("r-0001").first(4).map { |e| e["type"] }
    end
  end

  # Regression: invoked from an ignored dir, the mapped subdir does not exist
  # in the worktree. Falling back to the worktree root (r-12be) put the agent
  # in the enclosing repo, so wf refuses instead.
  def test_an_ignored_invocation_dir_refuses_before_any_event
    with_tmp do |dir|
      repo(dir)
      File.write(File.join(dir, ".gitignore"), "tmp/\n")
      run_git(dir, "add", ".gitignore")
      run_git(dir, "commit", "--quiet", "-m", "ignore")
      demo = File.join(dir, "tmp", "demo")
      FileUtils.mkdir_p(demo)
      r, store, adapter = runner(demo, WORKTREE_HELLO)
      err = assert_raises(Wf::Runner::Error) { r.start("x", run: "r-0001") }
      assert_match(%r{tmp/demo/ is not in .* at HEAD .*git init}, err.message)
      assert_empty store.runs
      assert_empty adapter.launches
      assert_empty run_git(dir, "worktree", "list", "--porcelain").scan(/^worktree /).drop(1)
    end
  end

  # A callable run: sees the repository's top level as repo_root, wherever
  # in the repo wf run started; the dogfood workflow's deliver_gate and
  # gate_diff resolve the main checkout's scripts from it.
  def test_the_launch_context_repo_root_is_the_top_level_from_a_subdirectory
    with_tmp do |dir|
      repo(dir)
      source = "worktree\nscript :probe, run: ->(c) { \"echo \#{c.repo_root}\" }\n" \
               "workflow(:fix) { step :check, by: :probe, exits: [:done] }\n"
      r, store, = runner(dir, source, invocation_dir: File.join(dir, "app", "ui"))
      assert_equal 0, (store.claim_run(Wf::SequenceIds.new(["r-0001"])) { |id| r.start("x", run: id) })
      started = store.events("r-0001").find { |e| e["type"] == "script.started" }
      assert_equal "echo #{dir}", started["payload"]["command"]

      dogfood, = trusted_definition(dir, File.read(File.expand_path("../workflow.rb", __dir__)))
      ctx = r.launch_context(role: nil, step: Struct.new(:name).new("deliver_gate"))
      assert_equal "#{dir}/bin/deliver --gate", r.resolve_value(dogfood.script(:deliver_gate).run, ctx)
      assert_equal "#{dir}/bin/gate-diff", r.resolve_value(dogfood.script(:gate_diff).run, ctx)
    end
  end

  def test_without_a_worktree_repo_root_is_nil
    with_tmp do |dir|
      repo(dir)
      source = "script :probe, run: ->(c) { \"echo [\#{c.repo_root.inspect}]\" }\n" \
               "workflow(:fix) { step :check, by: :probe, exits: [:done] }\n"
      r, store, = runner(dir, source)
      store.claim_run(Wf::SequenceIds.new(["r-0001"])) { |id| r.start("x", run: id) }
      started = store.events("r-0001").find { |e| e["type"] == "script.started" }
      assert_equal "echo [nil]", started["payload"]["command"]
    end
  end

  def test_a_missing_cwd_ends_the_run_without_launching
    with_tmp do |dir|
      repo(dir)
      r, store, adapter = runner(dir, WORKTREE_HELLO.sub(%(launch: "claude"), %(launch: "claude", cwd: "nope")))
      assert_equal 2, (store.claim_run(Wf::SequenceIds.new(["r-0001"])) { |id| r.start("x", run: id) })
      assert_empty adapter.launches
      assert_match(/cwd .*nope does not exist/, store.events("r-0001").last["payload"]["reason"])
    end
  end

  def test_a_relative_cwd_resolves_inside_the_worktree_and_callables_see_it
    with_tmp do |dir|
      repo(dir)
      source = WORKTREE_HELLO.sub(%(launch: "claude"), %(launch: ->(c) { "claude \#{c.worktree}" }, cwd: "app"))
      r, store, adapter = runner(dir, source)
      store.claim_run(Wf::SequenceIds.new(["r-0001"])) { |id| r.start("x", run: id) }
      wt = File.join(dir, ".wf", "worktrees", "r-0001")
      assert_equal File.join(wt, "app"), adapter.launches.first[:cwd]
      assert_equal "claude #{wt}", adapter.launches.first[:command]
    end
  end

  def test_a_group_capable_adapter_gets_one_group_per_run
    with_tmp do |dir|
      repo(dir)
      r, store, adapter = runner(dir, WORKTREE_HELLO,
                                 script: { "capabilities" => %w[status group],
                                           "on_prompt" => [[{ "post" => { "exit" => "done", "text" => "ok" } }]] })
      def adapter.group(path:, repo:, label:) = (@groups ||= []) << [path, repo, label] && "g-1"
      store.claim_run(Wf::SequenceIds.new(["r-0001"])) { |id| r.start("x", run: id) }
      opened = store.events("r-0001").find { |e| e["type"] == "group.opened" }
      assert_equal({ "mux" => "herdr", "group_id" => "g-1", "path" => File.join(dir, ".wf", "worktrees", "r-0001"), "label" => "r-0001" },
                   opened["payload"])
      assert_equal "g-1", adapter.launches.first[:group]
    end
  end

  # tmux opens a session for every run, worktree or not (cycle multiplexers, D20).
  def test_an_adapter_that_groups_every_run_gets_a_group_without_a_worktree
    with_tmp do |dir|
      r, store, adapter = runner(dir, %(mux :tmux, socket: "work"\n#{HELLO}), script: { "capabilities" => %w[group],
                                                       "on_prompt" => [[{ "post" => { "exit" => "done", "text" => "ok" } }]] })
      def adapter.group_each_run? = true
      def adapter.group(path:, repo:, label:) = (@grouped = [path, repo, label]) && "$3"
      def adapter.name = "tmux"
      store.claim_run(Wf::SequenceIds.new(["r-0001"])) { |id| r.start("x", run: id) }
      events = store.events("r-0001")
      assert_equal [dir, nil, "r-0001"], adapter.instance_variable_get(:@grouped)
      assert_equal({ "kind" => "tmux", "socket" => "work" },
                   events.find { |e| e["type"] == "workflow.bound" }.dig("payload", "mux"))
      assert_equal({ "mux" => "tmux", "group_id" => "$3", "path" => dir, "label" => "r-0001" },
                   events.find { |e| e["type"] == "group.opened" }["payload"])
      assert_equal "tmux", events.find { |e| e["type"] == "session.opened" }.dig("payload", "mux")
      refute(events.any? { |e| e["type"] == "worktree.created" })
      assert_equal "$3", adapter.launches.first[:group]
      assert_includes r.instance_variable_get(:@log).string,
                      "wf: warning: tmux reports no agent status, so turns end only by a result or turn_timeout"
    end
  end

  # Slice 07: a resumed run without a worktree launches into the session its
  # log recorded (the tmux adapter reopens it if it is gone).
  def test_a_resumed_run_without_a_worktree_keeps_its_recorded_group
    with_tmp do |dir|
      r, store, adapter = runner(dir, %(mux :tmux, socket: "work"\n#{HELLO}), script: { "capabilities" => %w[group],
                                                       "on_prompt" => [[{ "post" => { "exit" => "done", "text" => "ok" } }]] })
      def adapter.group_each_run? = true
      def adapter.group(**) = "$3"
      store.claim_run(Wf::SequenceIds.new(["r-0001"])) { |id| r.start("x", run: id) }
      fresh, = runner(dir, %(mux :tmux, socket: "work"\n#{HELLO}))
      workspace = fresh.send(:rebuild_workspace, store.events("r-0001"))
      assert_equal "$3", workspace.group
      assert_equal dir, workspace.root
    end
  end

  def test_a_group_capable_adapter_that_groups_only_worktrees_gets_none_without_one
    with_tmp do |dir|
      r, store, adapter = runner(dir, HELLO, script: { "capabilities" => %w[status group],
                                                       "on_prompt" => [[{ "post" => { "exit" => "done", "text" => "ok" } }]] })
      def adapter.group(**) = raise("no group without a worktree")
      store.claim_run(Wf::SequenceIds.new(["r-0001"])) { |id| r.start("x", run: id) }
      refute(store.events("r-0001").any? { |e| e["type"] == "group.opened" })
      assert_nil adapter.launches.first[:group]
    end
  end
end
