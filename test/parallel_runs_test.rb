# frozen_string_literal: true

require "test_helper"
require "open3"

# Several live runs in one state directory: each holds its own lock, and
# every view and write path asks about the run in front of it.
class ParallelRunsTest < Minitest::Test
  include WfTestHelpers

  def setup
    @tmp = File.realpath(Dir.mktmpdir("wf-parallel"))
    @env = { "WF_STATE_DIR" => File.join(@tmp, ".wf"), "XDG_STATE_HOME" => File.join(@tmp, "state") }
    @key = Wf::OwnerKey.init!(Wf::OwnerKey.dir(@env))
    @clock = Wf::FakeClock.new
    @store = Wf::Store.new(@env["WF_STATE_DIR"], clock: @clock)
  end

  def teardown = FileUtils.rm_rf(@tmp)

  def append(run, type, payload) = @store.append(run, type: type, author: "runner", payload: payload)

  def started(run)
    append(run, "workflow.bound", { "workflow" => "fix", "digest" => "d" })
    append(run, "run.started", { "cause" => "start" })
  end

  def owner_turn(run)
    started(run)
    append(run, "principal.bound", { "role" => "owner", "key_id" => @key.key_id, "public_key" => @key.public_key })
    append(run, "step.entered", { "from" => nil, "to" => "approve", "trigger" => "start", "turn" => 0,
                                  "exits" => %w[approve changes] })
    append(run, "turn.started", { "role" => "owner", "turn" => 1, "prompt_ref" => @store.put_blob("Merge #{run}?") })
  end

  def agent_turn(run)
    started(run)
    append(run, "step.entered", { "from" => nil, "to" => "build", "trigger" => "start", "turn" => 0,
                                  "exits" => %w[done blocked] })
    append(run, "turn.started", { "role" => "dev", "turn" => 1 })
  end

  def both_live(&) = @store.hold_run("r-a") { @store.hold_run("r-b", &) }

  def status(run)
    out = StringIO.new
    Wf::CLI.start(["status", run], env: @env, cwd: @tmp, out: out, err: StringIO.new, clock: @clock)
    out.string
  end

  def answer(*argv)
    err = StringIO.new
    code = Wf::Answer.new(env: @env, cwd: @tmp, clock: @clock).call(argv, out: StringIO.new, err: err)
    [code, err.string]
  end

  def post(run, *argv)
    err = StringIO.new
    env = { "WF_STATE_DIR" => @store.root, "WF_RUN" => run, "WF_ROLE" => "dev" }
    code = Wf::WritePath.new(env: env, clock: @clock).call(argv, out: StringIO.new, err: err)
    [code, err.string]
  end

  def test_two_live_runs_are_both_running_in_every_view
    owner_turn("r-a")
    @clock.sleep(60)
    owner_turn("r-b")
    both_live do
      assert_equal %w[r-a r-b], @store.live_runs
      inbox = Wf::Views::Inbox.build(@store, owner_key_id: @key.key_id, now: @clock.now)
      assert_equal [[:waiting, "r-b"], [:waiting, "r-a"]], inbox.map { |e| [e.kind, e.run] }
      assert_equal [%w[r-b running], %w[r-a running]],
                   Wf::Views::Runs.build(@store, now: @clock.now).map { |r| [r.run, r.state.to_s] }
      %w[r-a r-b].each do |run|
        assert_equal :running, Wf::Views::Run.build(@store, run: run, now: @clock.now).header.state
        assert_match(/^state:    running$/, status(run))
      end
    end
  end

  def test_a_running_log_whose_lock_no_one_holds_is_stale_and_refused
    owner_turn("r-a")
    agent_turn("r-b")
    @store.hold_run("r-live") do
      assert_equal %i[stale stale], Wf::Views::Inbox.build(@store, owner_key_id: @key.key_id, now: @clock.now).map(&:kind)
      before = [File.read(@store.events_path("r-a")), File.read(@store.events_path("r-b"))]
      code, err = answer("--run", "r-a", "approve", "ok")
      assert_equal 67, code
      assert_match(/\Awf: run r-a is not live \(no runner holds its lock\)\./, err)
      code, err = post("r-b", "step.reported", "exit=done", "x")
      assert_equal 67, code
      assert_match(/\Awf: run r-b is not live \(no runner holds its lock\)\./, err)
      assert_equal before, [File.read(@store.events_path("r-a")), File.read(@store.events_path("r-b"))]
    end
  end

  def test_an_answer_and_a_post_in_one_run_are_recorded_while_another_is_live
    owner_turn("r-a")
    agent_turn("r-c")
    owner_turn("r-b")
    @store.hold_run("r-a") do
      @store.hold_run("r-c") do
        @store.hold_run("r-b") do
          assert_equal 0, answer("--run", "r-a", "approve", "ok").first
          assert_equal 0, post("r-c", "step.reported", "exit=done", "built").first
        end
      end
    end
    assert_equal "step.reported", @store.events("r-a").last["type"]
    assert_equal "step.reported", @store.events("r-c").last["type"]
    assert_equal "turn.started", @store.events("r-b").last["type"]
  end

  # Two Runners on one state directory, in two threads, each with its own
  # fake adapter. Neither sends its first prompt until both runs are live
  # and both have seen the other live.
  def test_two_runs_end_to_end_share_a_state_directory
    repo = File.join(@tmp, "repo")
    FileUtils.mkdir_p(repo)
    git(repo, "init", "--quiet", "--initial-branch=main")
    File.write(File.join(repo, "README"), "hi\n")
    File.write(File.join(repo, ".gitignore"), ".wf/\n")
    git(repo, "add", "-A")
    git(repo, "commit", "--quiet", "-m", "init")
    definition, = trusted_definition(@tmp, "worktree\n#{HELLO}")
    state = File.join(repo, ".wf")
    barrier = Barrier.new(2)
    # Neither sends (and so can finish and release its lock) until both have
    # read live_runs: without it, one run could end before the other looks.
    seen = Barrier.new(2)
    seen_live = Queue.new

    threads = %w[r-1 r-2].map do |first|
      Thread.new do
        clock = Wf::FakeClock.new
        store = Wf::Store.new(state, clock: clock)
        post = lambda do |env, exit_name, text|
          Wf::WritePath.new(env: env, clock: clock)
                       .call(["step.reported", "exit=#{exit_name}", text], out: StringIO.new, err: StringIO.new)
        end
        adapter = Wf::Adapters::Fake.new({ "on_prompt" => [[{ "post" => { "exit" => "done", "text" => "ok" } }]] },
                                         clock: clock, post: post)
        adapter.define_singleton_method(:send_text) do |handle, text|
          barrier.wait
          seen_live << store.live_runs
          seen.wait
          super(handle, text)
        end
        runner = Wf::Runner.new(store: store, definition: definition, workflow: definition.workflow(:fix),
                                adapter: adapter, clock: clock, invocation_dir: repo, wf_bin_dir: "/wf",
                                env: {}, log: StringIO.new)
        # Both stubs offer r-1 first, so one of the two has to take r-2.
        store.claim_run(Wf::SequenceIds.new([first, "r-1", "r-2"].uniq)) { |id| [id, runner.start("x", run: id)] }
      end
    end
    results = threads.map { |t| t.join(30)&.value or flunk("a runner did not finish") }

    assert_equal %w[r-1 r-2], results.map(&:first).sort
    assert_equal [0, 0], results.map(&:last)
    2.times { assert_equal %w[r-1 r-2], seen_live.pop }
    store = Wf::Store.new(state, clock: @clock)
    assert_equal [], store.live_runs
    %w[r-1 r-2].each do |run|
      events = store.events(run)
      assert_equal [run], events.map { |e| e["run"] }.uniq, "#{run}'s log holds only its own events"
      assert_equal "done", events.last.dig("payload", "cause")
      wt = events.find { |e| e["type"] == "worktree.created" }["payload"]
      assert_equal ["wf/#{run}", File.join(state, "worktrees", run)], [wt["branch"], wt["path"]]
      assert_equal "wf/#{run}", git(wt["path"], "branch", "--show-current").strip
    end
  end

  # Waits until n threads have arrived.
  class Barrier
    def initialize(n)
      @n = n
      @mutex = Mutex.new
      @cond = ConditionVariable.new
    end

    def wait
      @mutex.synchronize do
        @n -= 1
        @n.zero? ? @cond.broadcast : @cond.wait(@mutex, 10)
        raise "barrier timed out" unless @n.zero?
      end
    end
  end

  def git(dir, *args)
    env = { "GIT_AUTHOR_NAME" => "t", "GIT_AUTHOR_EMAIL" => "t@example.com",
            "GIT_COMMITTER_NAME" => "t", "GIT_COMMITTER_EMAIL" => "t@example.com" }
    out, err, st = Open3.capture3(env, "git", "-C", dir, *args)
    raise err unless st.success?

    out
  end
end
