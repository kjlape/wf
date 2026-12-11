# frozen_string_literal: true

require "test_helper"
require "open3"
require "rbconfig"

# Cycle daemon 10: `wf daemon start` clears a leftover stop request and says
# how many runs are paused; `wf daemon resume <run> | --all` carries paused
# runs on in the daemon (its child: the fixture, wf with the fake adapter).
class DaemonResumeTest < Minitest::Test
  include WfTestHelpers

  CHILD = File.expand_path("fixtures/wf-daemon-child", __dir__)
  GIT_ENV = { "GIT_AUTHOR_NAME" => "t", "GIT_AUTHOR_EMAIL" => "t@example.invalid",
              "GIT_COMMITTER_NAME" => "t", "GIT_COMMITTER_EMAIL" => "t@example.invalid" }.freeze
  Status = Struct.new(:success?)
  NoRepo = Struct.new(:name, :state_root, :checkout)

  # :gated's first step waits until the test creates <tmp>/gate, so a stop
  # can be requested while it runs.
  WORKFLOW = <<~RUBY
    script :gate, run: "until [ -e ../gate ]; do sleep 0.01; done"
    script :prep, run: "true"
    script :finish, run: "true"
    script :slow, run: "echo $$ > pid && mv pid slow.pid; exec sleep 30"
    human :owner

    workflow :gated do
      step :gate, by: :gate
      step :finish, by: :finish
    end

    workflow :fix do
      step :prep, by: :prep
      step :approve, by: :owner, prompt: "Ship it?"
      step :finish, by: :finish
    end

    workflow :slow do
      step :slow, by: :slow
    end

    workflow :quick do
      step :prep, by: :prep
    end
  RUBY

  def setup
    # A short prefix: a unix socket path is limited to 107 bytes.
    @tmp = File.realpath(Dir.mktmpdir("wfd"))
    @env = { "XDG_STATE_HOME" => File.join(@tmp, "s"), "XDG_CONFIG_HOME" => File.join(@tmp, "c"),
             "HOME" => @tmp, "PATH" => ENV.fetch("PATH"), **GIT_ENV }
    @key = Wf::OwnerKey.init!(Wf::OwnerKey.dir(@env))
    @notes = repo("notes")
    @pids = []
    @threads = []
  end

  def teardown
    FileUtils.touch(File.join(@tmp, "gate")) # frees any gated script
    @threads.each { |t| t.join(10) }
    @daemon&.stop
    @thread&.join(5)
    pids = @pids + registry.all.filter_map { |e| e["pid"] }
    Dir.glob(File.join(@tmp, "*", "slow.pid")).each { |f| pids << File.read(f).to_i }
    pids.compact.uniq.each do |pid|
      Process.kill("KILL", -pid)
    rescue Errno::ESRCH, Errno::EPERM
      begin
        Process.kill("KILL", pid)
      rescue Errno::ESRCH, Errno::EPERM
        nil
      end
    end
    FileUtils.rm_rf(@tmp)
  end

  def repo(name)
    dir = File.join(@tmp, name)
    FileUtils.mkdir_p(dir)
    git(dir, "init", "--quiet", "--initial-branch=main")
    File.write(File.join(dir, "workflow.rb"), WORKFLOW)
    git(dir, "add", "-A")
    git(dir, "commit", "--quiet", "-m", "init")
    Wf::Trust.from_env(@env).trust!(Wf::Loader.digest(WORKFLOW))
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

  def wf(*args, cwd: @tmp)
    out = StringIO.new
    err = StringIO.new
    code = Wf::CLI.start(args, env: @env, cwd: cwd, out: out, err: err, clock: Wf::FakeClock.new)
    [code, out.string, err.string]
  end

  def wait_for(seconds = 15)
    deadline = Time.now + seconds
    until (got = yield)
      raise "timed out" if Time.now > deadline

      sleep 0.02
    end
    got
  end

  def flag = Wf::Daemon::StopFlag.new(@env)
  def registry = Wf::Daemon::Registry.new(Wf::Daemon::Paths.new(@env).held_dir)
  def store(dir = @notes) = Wf::Store.new(Wf::Project.resolve(cwd: dir, env: @env).state_root, clock: Wf::Clock.new)
  def state(run, dir = @notes) = Wf::Signatures.project(store(dir).events(run))
  def types(run, dir = @notes) = store(dir).events(run).map { |e| e["type"] }

  # A run in the daemon; its child's pid is kept for teardown.
  def background(*args, cwd: @notes)
    code, out, err = wf("run", *args, "--background", "x", cwd: cwd)
    assert_equal 0, code, err
    run = out[/\Awf: (r-\h+) started in the daemon/, 1] or flunk("no run id in #{out.inspect}")
    @pids << registry.all.find { |e| e["run"] == run }&.fetch("pid")
    run
  end

  # A run in a terminal (a thread of this process, with the fake adapter):
  # its thread, whose value is wf run's exit code.
  def terminal(workflow, cwd:)
    clock = Wf::FakeClock.new
    adapter = Wf::Adapters::Fake.new({}, clock: clock, post: ->(*) { 0 })
    thread = Thread.new do
      Wf::CLI.start(["run", workflow, "x"], env: @env, cwd: cwd, out: StringIO.new, err: StringIO.new, clock: clock,
                                            adapter: adapter)
    end
    @threads << thread
    thread
  end

  def after_resume(run, dir = @notes)
    events = store(dir).events(run)
    i = events.index { |e| e["type"] == "run.resumed" } or flunk("no run.resumed in #{run}")
    events[i..]
  end

  def test_resume_all_carries_every_paused_run_on_in_the_daemon_from_the_step_after_its_pause
    game = repo("game")
    start_daemon
    there = terminal("gated", cwd: game)
    here = background("gated")
    t = wait_for { store(game).runs.first }
    wait_for { types(here).include?("script.started") && types(t, game).include?("script.started") }

    flag.write!(why: "kernel update")
    FileUtils.touch(File.join(@tmp, "gate"))
    assert_equal 75, there.value
    wait_for { state(here).state == :paused && state(t, game).state == :paused }
    wait_for { registry.all.empty? }
    flag.clear!

    code, out, err = wf("daemon", "resume", "--all")
    assert_equal 0, code, err
    # The terminal run paused first (its clock is a fake one, weeks earlier).
    assert_equal "wf: resumed 2 runs (#{t}@game, #{here}@notes)\n", out

    [[here, @notes], [t, game]].each do |run, dir|
      wait_for { state(run, dir).state == :done }
      events = after_resume(run, dir)
      assert_equal({ "by" => "owner", "paused_seq" => events.first["seq"] - 1 }, events.first["payload"])
      assert_equal ["run.started", "resume"], [events[1]["type"], events[1]["payload"]["cause"]]
      assert_equal ["step.entered", "finish"], [events[2]["type"], events[2]["payload"]["to"]]
      key = registry.key(store(dir).root, run)
      log = File.join(Wf::Daemon::Paths.new(@env).dir, "logs", "#{key}.log")
      assert_includes File.read(log), "wf: run #{run} resumed after its pause (kernel update)"
    end
    wait_for { registry.all.empty? }
  end

  def test_a_run_paused_waiting_on_the_owner_resumes_and_takes_the_owners_answer
    start_daemon
    run = background("fix")
    wait_for { state(run).turn_open && state(run).turn_role == "owner" }
    flag.write!(why: "maintenance")
    wait_for { state(run).state == :paused }
    assert_equal "owner", state(run).paused[:waiting]
    wait_for { registry.all.empty? }
    flag.clear!

    code, out, err = wf("daemon", "resume", run) # a plain id, unique on the machine
    assert_equal 0, code, err
    assert_equal "wf: resumed #{run}@notes\n", out
    @pids << registry.all.first&.fetch("pid")
    wait_for { state(run).state == :running && state(run).turn_open && state(run).turn_role == "owner" }

    assert_instance_of Wf::Actions::Answer::Ok,
                       Wf::Actions::Answer.call(store: store, run: run, exit: "done", text: "ship it", key: @key)
    wait_for { state(run).state == :done }
    assert_equal "resume", after_resume(run)[1]["payload"]["cause"]
  end

  def test_a_run_that_is_not_paused_is_refused
    start_daemon
    stale = background("slow")
    pid = registry.all.first["pid"]
    wait_for { File.exist?(File.join(@notes, "slow.pid")) }
    Process.kill("KILL", pid)
    wait_for { !store.live?(stale) }

    code, out, err = wf("daemon", "resume", "#{stale}@notes")
    assert_equal [1, ""], [code, out]
    assert_equal "wf: #{stale}@notes is stale; only a paused run is resumed here " \
                 "(a stale one: wf resume --background)\n", err

    done = background("quick")
    wait_for { state(done).state == :done }
    code, _out, err = wf("daemon", "resume", done)
    assert_equal 1, code
    assert_match(/\Awf: #{done}@notes is done; only a paused run is resumed here/, err)

    code, _out, err = wf("daemon", "resume", "r-0000")
    assert_equal [1, "wf: no run r-0000 on this machine\n"], [code, err]
  end

  def paused_run(name, run, at: "2026-12-04T08:58:00Z")
    root = File.join(@tmp, name, ".wf")
    st = Wf::Store.new(root, clock: Wf::FakeClock.new(Time.iso8601(at)))
    Wf::Projects.new(@env).note(NoRepo.new(name, root, nil))
    st.append(run, type: "workflow.bound", author: "runner", payload: { "workflow" => "fix" })
    st.append(run, type: "run.started", author: "runner", payload: {})
    st.append(run, type: "run.paused", author: "runner",
                   payload: { "by" => "owner", "why" => "maintenance", "stop" => "s-1a2b", "waiting" => nil })
    st
  end

  def test_resume_is_refused_while_a_stop_is_requested_and_without_a_daemon
    paused_run("alpha", "r-aaaa")
    code, out, err = wf("daemon", "resume", "--all")
    assert_equal [1, "", "wf: the daemon is not running; wf daemon start\n"], [code, out, err]

    start_daemon
    flag.write!(why: "maintenance")
    ["--all", "r-aaaa@alpha"].each do |arg|
      code, out, err = wf("daemon", "resume", arg)
      assert_equal [1, "", "wf: wf is stopping; wf daemon start first\n"], [code, out, err]
    end
    assert_equal :paused, Wf::Signatures.project(Wf::Store.new(File.join(@tmp, "alpha", ".wf"), clock: Wf::FakeClock.new).events("r-aaaa")).state
  end

  def test_resume_all_with_nothing_paused_says_so
    start_daemon
    assert_equal [0, "wf: no runs are paused\n", ""], wf("daemon", "resume", "--all")
  end

  def test_start_clears_a_leftover_stop_request_and_says_how_many_runs_are_paused
    paused_run("alpha", "r-aaaa")
    paused_run("beta", "r-bbbb")
    flag.write!(why: "maintenance")
    unit = File.join(@env["HOME"], ".config", "systemd", "user", "wf-daemon.service")
    FileUtils.mkdir_p(File.dirname(unit))
    File.write(unit, "[Service]\n")
    systemctl = lambda do |*argv|
      next ["", "", Status.new(true)] if argv.last == "show-environment"
      refute flag.request, "the request is cleared before the daemon starts"
      start_daemon
      ["", "", Status.new(true)]
    end
    out = StringIO.new
    err = StringIO.new
    code = Wf::Daemon::Command.new(env: @env, cwd: @tmp, out: out, err: err, clock: Wf::Clock.new,
                                   bin_dir: Wf::CLI::BIN_DIR, run: systemctl).call(["start"])
    assert_equal 0, code, err.string
    assert_equal "wf: the daemon is running (wf #{Wf::VERSION}, pid #{Process.pid}); " \
                 "2 runs are paused (wf daemon resume --all, or wf tui)\n", out.string
    refute File.exist?(flag.path)
  end
end
