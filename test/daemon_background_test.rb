# frozen_string_literal: true

require "test_helper"
require "open3"
require "rbconfig"

# Cycle daemon 05: `wf run --background` hands the run to the daemon, whose
# child (the fixture: wf itself with the fake adapter) holds it until it ends.
class DaemonBackgroundTest < Minitest::Test
  include WfTestHelpers

  CHILD = File.expand_path("fixtures/wf-daemon-child", __dir__)
  GIT_ENV = { "GIT_AUTHOR_NAME" => "t", "GIT_AUTHOR_EMAIL" => "t@example.invalid",
              "GIT_COMMITTER_NAME" => "t", "GIT_COMMITTER_EMAIL" => "t@example.invalid" }.freeze

  WORKFLOW = <<~RUBY
    script :prep, run: "true"
    script :finish, run: "true"
    script :slow, run: "echo $$ > pid && mv pid slow.pid; exec sleep 30"
    human :owner

    workflow :fix do
      step :prep, by: :prep
      step :approve, by: :owner, prompt: "Ship it?"
      step :finish, by: :finish
    end

    workflow :slow do
      step :slow, by: :slow
    end

    workflow :ticket, inputs: [:id] do
      step :prep, by: :prep
    end
  RUBY

  NO_BASE = <<~RUBY
    script :prep, run: "true"
    worktree base: "no-such-branch"

    workflow :fix do
      step :prep, by: :prep
    end
  RUBY

  def setup
    # A short prefix: a unix socket path is limited to 107 bytes.
    @tmp = File.realpath(Dir.mktmpdir("wfd"))
    @env = { "XDG_STATE_HOME" => File.join(@tmp, "s"), "XDG_CONFIG_HOME" => File.join(@tmp, "c"),
             "HOME" => @tmp, "PATH" => ENV.fetch("PATH"), **GIT_ENV }
    @key = Wf::OwnerKey.init!(Wf::OwnerKey.dir(@env))
    @repo = repo("notes", WORKFLOW)
    @pids = []
  end

  def teardown
    @daemon&.stop
    @thread&.join(5)
    pids = @pids.compact + Wf::Daemon::Registry.new(Wf::Daemon::Paths.new(@env).held_dir).all.filter_map { |e| e["pid"] }
    Dir.glob(File.join(@tmp, "*", "slow.pid")).each { |f| pids << File.read(f).to_i }
    pids.uniq.each do |pid|
      Process.kill("KILL", -pid)
    rescue Errno::ESRCH, Errno::EPERM
      begin
        Process.kill("KILL", pid)
      rescue Errno::ESRCH, Errno::EPERM
        nil
      end
    end
    pids.each do |pid|
      Process.wait(pid, Process::WNOHANG)
    rescue Errno::ECHILD
      nil
    end
    FileUtils.rm_rf(@tmp)
  end

  def repo(name, source, trust: true)
    dir = File.join(@tmp, name)
    FileUtils.mkdir_p(dir)
    git(dir, "init", "--quiet", "--initial-branch=main")
    File.write(File.join(dir, "workflow.rb"), source)
    git(dir, "add", "-A")
    git(dir, "commit", "--quiet", "-m", "init")
    Wf::Trust.from_env(@env).trust!(Wf::Loader.digest(source)) if trust
    dir
  end

  def git(dir, *args)
    out, err, st = Open3.capture3(GIT_ENV, "git", "-C", dir, *args)
    raise err unless st.success?

    out
  end

  def start_daemon
    @daemon = Wf::Daemon.new(env: @env, out: StringIO.new, signals: [], wf_argv: [RbConfig.ruby, CHILD])
    @thread = Thread.new { @daemon.run }
    wait_for { Wf::Daemon::Client.running?(@env) }
  end

  def wf(*args, cwd: @repo)
    out = StringIO.new
    err = StringIO.new
    code = Wf::CLI.start(args, env: @env, cwd: cwd, out: out, err: err, clock: Wf::FakeClock.new)
    [code, out.string, err.string]
  end

  def wait_for(seconds = 10)
    deadline = Time.now + seconds
    until (got = yield)
      raise "timed out" if Time.now > deadline

      sleep 0.02
    end
    got
  end

  def registry = Wf::Daemon::Registry.new(Wf::Daemon::Paths.new(@env).held_dir)
  def store(dir = @repo) = Wf::Store.new(Wf::Project.resolve(cwd: dir, env: @env).state_root, clock: Wf::Clock.new)
  def state(run, dir = @repo) = Wf::Signatures.project(store(dir).events(run))

  # Exited and reaped (a zombie still answers signal 0).
  def gone?(pid)
    Process.kill(0, pid)
    false
  rescue Errno::ESRCH
    true
  end

  def background(*args, cwd: @repo)
    started = Time.now
    code, out, err = wf("run", *args, cwd: cwd)
    assert_equal 0, code, err
    assert_operator Time.now - started, :<, 5
    run = out[/\Awf: (r-\h+) started in the daemon/, 1] or flunk("no run id in #{out.inspect}")
    @pids << registry.all.find { |e| e["run"] == run }&.fetch("pid")
    [run, out]
  end

  def test_a_background_run_is_held_by_the_daemons_child_and_delivers_when_the_owner_answers
    start_daemon
    run, out = background("fix", "--background", "x")
    assert_equal "wf: #{run} started in the daemon (notes, fix)\n" \
                 "wf: follow it with: wf show #{run}@notes, or wf tui\n", out

    entry = registry.all.find { |e| e["run"] == run } or flunk("no registry entry")
    assert_equal [store.root, @repo, "notes", "fix"], entry.values_at("root", "dir", "project", "workflow")
    pid = entry["pid"]
    refute_equal Process.pid, pid

    assert store.live?(run)
    assert_equal "#{pid} #{run}", File.read(store.run_lock_path(run)).strip

    status = Wf::Daemon::Client.request(@env, { "op" => "status" })
    held = status["held"].find { |h| h["run"] == run } or flunk("status does not list #{run}")
    assert_equal [store.root, pid, @repo, "notes"], held.values_at("root", "pid", "dir", "project")

    wait_for { state(run).turn_open && state(run).turn_role == "owner" }
    code, out, = wf("daemon", "status")
    assert_equal 0, code
    line = out.lines.find { |l| l.include?("#{run}@notes") } or flunk("wf daemon status: #{out}")
    assert_includes line, "waiting on the owner"
    refute_includes line, "in a terminal"

    answer = Wf::Actions::Answer.call(store: store, run: run, exit: "done", text: "ship it", key: @key)
    assert_instance_of Wf::Actions::Answer::Ok, answer
    wait_for { state(run).state == :done }
    wait_for { gone?(pid) && registry.all.empty? }
    log = File.read(entry["log"])
    assert_includes log, "run #{run} started: workflow fix"
  end

  def test_a_child_that_fails_before_run_started_is_an_error_naming_its_line_and_leaves_no_entry
    start_daemon
    dir = repo("nobase", NO_BASE)
    code, out, err = wf("run", "fix", "--background", "x", cwd: dir)
    assert_equal 1, code
    assert_empty out
    assert_match(/no-such-branch/, err)
    assert_equal 1, err.lines.size, err
    assert_empty registry.all
  end

  def test_a_child_killed_mid_script_keeps_its_entry
    start_daemon
    run, = background("slow", "--background", "x")
    pid = registry.all.first["pid"]
    wait_for { File.exist?(File.join(@repo, "slow.pid")) }
    Process.kill("KILL", pid)
    wait_for { gone?(pid) }
    wait_for { @daemon.children.count.zero? } # the entry is judged as its child is reaped
    assert_equal [run], registry.all.map { |e| e["run"] }
    assert_equal :running, state(run).state
    refute store.live?(run)
  end

  # SIGCHLD wakes the loop: a child that exits is reaped at once, not at the
  # next tick (Server::TICK, 1 s), so a graceful stop ends as soon as the last
  # child does.
  def test_a_child_that_exits_is_reaped_well_within_a_tick
    start_daemon
    background("slow", "--background", "x")
    pid = registry.all.first["pid"]
    Process.kill("KILL", pid)
    killed = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    wait_for { @daemon.children.count.zero? }
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - killed, :<, 0.5
  end

  def test_untrusted_and_missing_inputs_are_refused_as_wf_run_refuses_them_before_any_request
    untrusted = repo("untrusted", WORKFLOW.sub("true", "true # changed"), trust: false)
    code, _out, err = wf("run", "fix", "--background", "x", cwd: untrusted)
    assert_equal 1, code
    assert_match(/is not trusted/, err)
    refute_match(/daemon/, err)

    code, _out, err = wf("run", "ticket", "--background", "x")
    assert_equal 64, code
    assert_match(/workflow :ticket needs --input id=<value>/, err)
    refute_match(/daemon/, err)
  end

  # Multiplexers 05 (D12, D18): a daemon started from inside tmux holds the
  # caller's TMUX and TMUX_PANE; a child never inherits them, or its plain
  # tmux would drift to that server. A request's TMUX_TMPDIR, which moves the
  # default server's socket, reaches the child.
  def test_a_child_never_inherits_the_daemons_tmux_and_takes_the_requests_tmux_tmpdir
    with_tmp do |dir|
      daemon_env = { "PATH" => ENV.fetch("PATH"), "TMUX" => "/tmp/tmux-1/default,1,0", "TMUX_PANE" => "%3" }
      spawner = Wf::Daemon::Spawner.new(env: daemon_env, wf_argv: ["env"])
      request = Wf::Daemon.request_env("env" => { "TMUX_TMPDIR" => "/srv/tmux", "TMUX" => "/elsewhere,2,0" })
      log = File.join(dir, "child.log")
      _, status = Process.wait2(spawner.spawn([], dir: dir, env: request, root: File.join(dir, ".wf"), log: log))
      assert status.success?
      vars = File.read(log).lines(chomp: true).to_h { _1.split("=", 2) }
      assert_equal "/srv/tmux", vars["TMUX_TMPDIR"]
      refute vars.key?("TMUX"), vars.inspect
      refute vars.key?("TMUX_PANE"), vars.inspect
    end
  end

  def test_no_daemon_is_refused
    code, out, err = wf("run", "fix", "--background", "x")
    assert_equal 1, code
    assert_empty out
    assert_equal "wf: the daemon is not running; wf daemon start (or wf daemon install), or run without --background\n",
                 err
  end

  def test_the_flag_may_come_among_the_inputs_and_inputs_reach_the_child
    start_daemon
    run, = background("ticket", "--input", "id=7", "--background", "x")
    wait_for { state(run).state == :done }
    assert_equal({ "id" => "7" }, store.events(run).find { |e| e["type"] == "run.started" }["payload"]["inputs"])
  end

  def test_wf_daemon_run_names_the_id_a_run_claims
    run_here = lambda do
      err = StringIO.new
      clock = Wf::FakeClock.new
      code = Wf::CLI.start(%w[run ticket --input id=1 x], env: @env.merge("WF_DAEMON_RUN" => "r-beef"), cwd: @repo,
                                                          out: StringIO.new, err: err, clock: clock,
                                                          adapter: Wf::Adapters::Fake.new({}, clock: clock, post: ->(*) { 0 }))
      [code, err.string]
    end
    code, err = run_here.call
    assert_equal 0, code, err
    assert_equal ["r-beef"], store.runs

    assert_equal [1, "wf: run id r-beef is already taken\n"], run_here.call
  end

  # Review: the id the daemon handed a run is that run's alone; a `wf run` a
  # script step starts (in the same project) claims its own.
  def test_a_nested_wf_run_from_a_script_step_does_not_claim_the_daemon_run_id
    dir = repo("nested", <<~RUBY)
      script :inner, run: "true"
      script :spawn, run: %(#{RbConfig.ruby} #{CHILD} run inner y)

      workflow :outer do
        step :spawn, by: :spawn
      end

      workflow :inner do
        step :inner, by: :inner
      end
    RUBY
    out, err, st = Open3.capture3(@env.merge("WF_DAEMON_RUN" => "r-beef"), RbConfig.ruby, CHILD, "run", "outer", "x",
                                  chdir: dir, unsetenv_others: true)
    assert st.success?, out + err
    runs = store(dir).runs
    assert_includes runs, "r-beef"
    assert_equal 2, runs.size, out + err
    nested = (runs - ["r-beef"]).first
    assert_equal :done, state(nested, dir).state
    assert_equal :done, state("r-beef", dir).state
  end

  def test_a_crashed_background_run_resumes_in_the_daemon_and_delivers
    start_daemon
    run, = background("fix", "--background", "x")
    first = registry.all.first["pid"]
    wait_for { state(run).turn_open && state(run).turn_role == "owner" }
    Process.kill("KILL", first)
    wait_for { gone?(first) && !store.live?(run) }

    code, out, err = wf("resume", "#{run}@notes", "--background", cwd: @tmp)
    assert_equal 0, code, err
    assert_equal "wf: #{run}@notes resumed in the daemon\n", out
    entry = registry.all.first
    @pids << entry["pid"]
    refute_equal first, entry["pid"]
    assert_equal [run, store.root, @repo], entry.values_at("run", "root", "dir")
    assert_equal "#{entry["pid"]} #{run}", File.read(store.run_lock_path(run)).strip
    assert_equal 2, store.events(run).count { |e| e["type"] == "run.started" }

    code, _out, err = wf("resume", run, "--background")
    assert_equal 1, code
    assert_match(/is live/, err)

    wait_for { state(run).turn_open && state(run).turn_role == "owner" }
    assert_instance_of Wf::Actions::Answer::Ok,
                       Wf::Actions::Answer.call(store: store, run: run, exit: "done", text: "ok", key: @key)
    wait_for { state(run).state == :done }
    wait_for { registry.all.empty? }
  end

  def resume_op(run) = Wf::Daemon::Client.request(@env, { "op" => "resume", "root" => store.root, "dir" => @repo,
                                                           "run" => run, "env" => {} })

  def test_the_resume_op_refuses_a_run_its_child_holds
    start_daemon
    run, = background("slow", "--background", "x")
    before = registry.all
    answer = resume_op(run)
    assert_equal [false, "wf: run #{run} is already held by the daemon (pid #{before.first["pid"]})"],
                 answer.values_at("ok", "error")
    assert_equal before, registry.all
  end

  def test_the_resume_op_answers_the_childs_refusal_and_leaves_the_registry_as_it_was
    start_daemon
    run, = background("slow", "--background", "x")
    pid = registry.all.first["pid"]
    wait_for { File.exist?(File.join(@repo, "slow.pid")) }
    Process.kill("KILL", pid)
    wait_for { gone?(pid) }
    stale = registry.all
    assert_equal [run], stale.map { |e| e["run"] }

    # The workflow is no longer trusted: the child's wf resume refuses it.
    digest = Wf::Loader.digest(WORKFLOW)
    File.delete(File.join(Wf::Trust.from_env(@env).dir, digest))
    answer = resume_op(run)
    assert_equal false, answer["ok"]
    assert_match(/not trusted.*wf trust #{digest}/, answer["error"])
    assert_equal stale, registry.all
    Wf::Trust.from_env(@env).trust!(digest)

    done, = background("ticket", "--input", "id=1", "--background", "x")
    wait_for { state(done).state == :done && registry.all.size == 1 }
    answer = resume_op(done)
    assert_equal [false, "run #{done} ended done; only a stale or paused run can be resumed"], answer.values_at("ok", "error")
    assert_equal stale, registry.all
  end
end
