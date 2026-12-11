# frozen_string_literal: true

require "test_helper"
require "open3"
require "rbconfig"
require "wf/tui"

# Cycle daemon 12: the TUI's n and stale y go to the daemon when it runs, and
# to a herdr tab (the fake adapter here) when it doesn't. The daemon runs in
# a thread on a temp state dir; its children are the fixture wf.
class TuiDaemonTest < Minitest::Test
  include WfTestHelpers

  CHILD = File.expand_path("fixtures/wf-daemon-child", __dir__)
  GIT_ENV = { "GIT_AUTHOR_NAME" => "t", "GIT_AUTHOR_EMAIL" => "t@example.invalid",
              "GIT_COMMITTER_NAME" => "t", "GIT_COMMITTER_EMAIL" => "t@example.invalid" }.freeze

  WORKFLOW = <<~RUBY
    script :prep, run: "true"
    human :owner

    workflow :fix do
      step :prep, by: :prep
      step :approve, by: :owner, prompt: "Ship it?"
    end

    workflow :ticket, inputs: [:id] do
      step :prep, by: :prep
    end
  RUBY

  def setup
    # A short prefix: a unix socket path is limited to 107 bytes.
    @tmp = File.realpath(Dir.mktmpdir("wft"))
    @env = { "XDG_STATE_HOME" => File.join(@tmp, "s"), "XDG_CONFIG_HOME" => File.join(@tmp, "c"),
             "HOME" => @tmp, "PATH" => ENV.fetch("PATH"), **GIT_ENV }
    @key = Wf::OwnerKey.init!(Wf::OwnerKey.dir(@env))
    @repo = File.join(@tmp, "notes")
    FileUtils.mkdir_p(@repo)
    git("init", "--quiet", "--initial-branch=main")
    File.write(File.join(@repo, "workflow.rb"), WORKFLOW)
    git("add", "-A")
    git("commit", "--quiet", "-m", "init")
    Wf::Trust.from_env(@env).trust!(Wf::Loader.digest(WORKFLOW))
    @pids = []
  end

  def teardown
    stop_daemon
    (@pids + registry.all.filter_map { |e| e["pid"] }).compact.uniq.each do |pid|
      Process.kill("KILL", -pid)
    rescue Errno::ESRCH, Errno::EPERM
      nil
    end
    FileUtils.rm_rf(@tmp)
  end

  def git(*args)
    _out, err, st = Open3.capture3(GIT_ENV, "git", "-C", @repo, *args)
    raise err unless st.success?
  end

  def start_daemon
    @daemon = Wf::Daemon.new(env: @env, out: StringIO.new, signals: [], wf_argv: [RbConfig.ruby, CHILD])
    @thread = Thread.new { @daemon.run }
    wait_for { Wf::Daemon::Client.running?(@env) }
  end

  def stop_daemon
    @daemon&.stop
    @thread&.join(5)
    @daemon = @thread = nil
  end

  def wait_for(seconds = 10)
    deadline = Time.now + seconds
    until (got = yield)
      raise "timed out" if Time.now > deadline

      sleep 0.02
    end
    got
  end

  def adapter = @adapter ||= Wf::Adapters::Fake.new({}, clock: Wf::FakeClock.new, post: ->(*) { 0 })
  def cli = Wf::CLI.new(env: @env, cwd: @repo, out: StringIO.new, err: StringIO.new, clock: Wf::FakeClock.new,
                        adapter: adapter)
  def registry = Wf::Daemon::Registry.new(Wf::Daemon::Paths.new(@env).held_dir)
  def store = Wf::Store.new(Wf::Project.resolve(cwd: @repo, env: @env).state_root, clock: Wf::Clock.new)
  def state(run) = Wf::Signatures.project(store.events(run))
  def stores = Wf::Stores.for(Wf::Project.resolve(cwd: @repo, env: @env), env: @env, clock: Wf::FakeClock.new)
  def start(workflow, request) = cli.send(:tui_start, workflow, request)
  def resume(run) = cli.send(:tui_resume, stores, run)

  def gone?(pid)
    Process.kill(0, pid)
    false
  rescue Errno::ESRCH
    true
  end

  def held(run)
    entry = registry.all.find { |e| e["run"] == run } or flunk("the daemon holds no #{run}")
    @pids << entry["pid"]
    entry
  end

  # A run the daemon started, waiting on the owner, whose child was killed.
  def stale_run
    r = start("fix", "x")
    pid = held(r.run)["pid"]
    wait_for { state(r.run).turn_open && state(r.run).turn_role == "owner" }
    Process.kill("KILL", pid)
    wait_for { gone?(pid) && !store.live?(r.run) }
    r.run
  end

  # Starting

  def test_n_starts_the_run_in_the_daemon_when_it_runs
    start_daemon
    r = start("fix", "x")
    assert_instance_of Wf::Tui::StartRun::Ok, r
    assert_nil r.tab
    assert_match(/\Ar-\h+\z/, r.run)
    entry = held(r.run)
    assert_equal [store.root, @repo, "fix"], entry.values_at("root", "dir", "workflow")
    assert store.live?(r.run)
    assert_empty adapter.launches
  end

  def test_leading_input_lines_reach_the_daemons_run
    start_daemon
    r = start("ticket", "--input id=7\nx")
    assert_instance_of Wf::Tui::StartRun::Ok, r
    wait_for { state(r.run).state == :done }
    started = store.events(r.run).find { |e| e["type"] == "run.started" }
    assert_equal({ "id" => "7" }, started["payload"]["inputs"])
  end

  def test_n_opens_a_tab_as_before_without_a_daemon
    r = start("fix", "x")
    assert_equal Wf::Tui::StartRun::Ok.new(workflow: "fix", tab: "fake-tab-1"), r
    assert_equal "wf run fix", adapter.launches.first[:label]
  end

  def test_a_stopping_daemon_refuses_the_start_and_no_tab_opens
    start_daemon
    Wf::Daemon::StopFlag.new(@env).write!(why: "reboot")
    r = start("fix", "x")
    assert_instance_of Wf::Tui::StartRun::Rejected, r
    assert_match(/stopping \(reboot\)/, r.message)
    assert_empty adapter.launches
    assert_empty registry.all
  end

  def test_the_daemons_refusal_is_the_rejection
    start_daemon
    digest = Wf::Loader.digest(WORKFLOW)
    File.delete(File.join(Wf::Trust.from_env(@env).dir, digest))
    r = start("fix", "x")
    assert_instance_of Wf::Tui::StartRun::Rejected, r
    assert_match(/not trusted.*wf trust #{digest}/, r.message)
    assert_empty adapter.launches
  end

  # The form asks for declared inputs, but StartRun.via_daemon sends what it
  # is given (a form loaded before workflow.rb gained an input): the child
  # refuses, and the rejection names the input, not wf run's usage line.
  def test_a_start_missing_an_input_is_rejected_with_the_line_that_names_it
    start_daemon
    r = start("ticket", "x")
    assert_instance_of Wf::Tui::StartRun::Rejected, r
    assert_equal "wf: workflow :ticket needs --input id=<value>", r.message
    assert_empty registry.all
  end

  # Resuming

  def test_y_resumes_a_stale_run_in_the_daemon_when_it_runs
    start_daemon
    run = stale_run
    r = resume(run)
    assert_equal Wf::Tui::StartRun::ResumeOk.new(run: run, tab: nil), r
    entry = held(run)
    assert_equal [store.root, @repo], entry.values_at("root", "dir")
    wait_for { store.live?(run) }
    assert_equal 2, store.events(run).count { |e| e["type"] == "run.started" }
    assert_empty adapter.launches
  end

  def test_y_opens_a_tab_as_before_without_a_daemon
    start_daemon
    run = stale_run
    stop_daemon
    r = resume(run)
    assert_equal Wf::Tui::StartRun::ResumeOk.new(run: run, tab: "fake-tab-1"), r
    assert_equal "wf resume #{run}", adapter.launches.first[:label]
  end

  def test_a_stopping_daemon_refuses_the_resume_and_no_tab_opens
    start_daemon
    run = stale_run
    Wf::Daemon::StopFlag.new(@env).write!(why: "reboot")
    r = resume(run)
    assert_instance_of Wf::Tui::StartRun::Rejected, r
    assert_match(/stopping \(reboot\)/, r.message)
    assert_empty adapter.launches
    refute store.live?(run)
  end

  # Notices

  def test_the_start_notice_names_the_run_in_the_daemon
    a = Wf::Tui::App.new(owner_key_id: "k", state_dir: "/s")
                    .update(Wf::Tui::App::Poll.new(entries: [], now: Time.now))
                    .update("n").update(Wf::Tui::App::Workflows.new(names: %w[fix], error: nil))
    a = "x".chars.reduce(a) { |x, c| x.update(c) }.update(:submit)
    ok = a.update(Wf::Tui::App::Answered.new(Wf::Tui::StartRun::Ok.new(workflow: "fix", tab: nil, run: "r-c41a")))
    assert_equal "r-c41a started in the daemon", ok.notice
  end

  def test_the_resume_notice_says_in_the_daemon
    resume = ->(run) { Wf::Tui::StartRun::ResumeOk.new(run: run, tab: nil) }
    assert_equal "resuming r-20d4@beta in the daemon", Wf::Tui.resume_notice(resume, "r-20d4@beta")
    tab = ->(run) { Wf::Tui::StartRun::ResumeOk.new(run: run, tab: "w1:t3") }
    assert_equal "resuming r-3 in tab w1:t3", Wf::Tui.resume_notice(tab, "r-3")
  end

  # Cycle daemon 13: paused runs, S and the top line

  def resume_paused(run) = cli.send(:tui_resume_paused, stores, run)
  def machine = cli.send(:tui_machine)
  def flag = Wf::Daemon::StopFlag.new(@env)

  # A run the daemon started, paused waiting on the owner; the flag is
  # cleared again, so the daemon is still running.
  def paused_run
    r = start("fix", "x")
    held(r.run)
    wait_for { state(r.run).turn_open && state(r.run).turn_role == "owner" }
    flag.write!(why: "maintenance")
    wait_for { state(r.run).state == :paused }
    wait_for { registry.all.empty? }
    flag.clear!
    r.run
  end

  def test_y_resumes_a_paused_run_in_the_daemon
    start_daemon
    run = paused_run
    assert_equal Wf::Tui::StartRun::ResumeOk.new(run: run, tab: nil), resume_paused(run)
    held(run)
    wait_for { state(run).state == :running && store.live?(run) }
    assert_includes store.events(run).map { |e| e["type"] }, "run.resumed"
    assert_empty adapter.launches
  end

  def test_a_paused_run_without_a_daemon_says_start_it
    start_daemon
    run = paused_run
    stop_daemon
    r = resume_paused(run)
    assert_equal Wf::Tui::StartRun::Rejected.new(message: "wf: the daemon is not running; wf daemon start"), r
    assert_equal :paused, state(run).state
    assert_empty adapter.launches
  end

  def test_a_paused_run_is_not_resumed_while_stopping
    start_daemon
    run = paused_run
    flag.write!(why: "reboot")
    assert_instance_of Wf::Tui::StartRun::Rejected, resume_paused(run)
    assert_equal :paused, state(run).state
  end

  def test_s_starts_a_stop_and_the_top_line_counts_the_runs_to_pause
    start_daemon
    r = start("fix", "x")
    held(r.run)
    wait_for { store.live?(r.run) }
    assert_equal Wf::Tui::App::Machine.new(held: Set[[store.root, r.run]]), machine
    notice = cli.send(:tui_stop, "kernel update")
    assert_equal "stopping (kernel update): every run pauses at its next step", notice
    assert_equal "kernel update", flag.request[:why]
    m = machine
    assert m.stopping
    assert_equal "kernel update", m.why
    assert_includes [0, 1], m.to_pause # 1 until the run pauses
    wait_for { state(r.run).state == :paused }
    # The daemon exits once childless. Its socket closes before its lock is
    # let go of, and in between which runs it holds is unknown (held: nil).
    wait_for { !Wf::Daemon.lock_held?(Wf::Daemon::Paths.new(@env).lock) }
    assert_equal Wf::Tui::App::Machine.new(stopping: true, why: "kernel update", to_pause: 0, held: Set.new), machine
  end

  def test_a_stop_without_a_daemon_writes_the_request
    assert_equal "stopping: every run pauses at its next step", cli.send(:tui_stop, nil)
    assert_equal Wf::Tui::App::Machine.new(stopping: true, held: Set.new), machine
    refute Wf::Daemon::Stopping.waiting?(@env), "S kept the stopping lock: no start could follow"
  end

  def test_the_daemons_version_shows_only_when_it_is_not_this_wf
    start_daemon
    assert_nil machine.version
    stop_daemon
    assert_nil machine.version
    c = cli
    c.define_singleton_method(:tui_daemon_version) { |_status| "0.3.0" }
    assert_equal "0.3.0", c.send(:tui_machine).version
  end

  # It holds its lock and does not answer: nothing says which runs it holds.
  def test_a_daemon_that_does_not_answer_leaves_the_held_runs_unknown
    assert_empty machine.held, "no daemon holds no run"
    lock = Wf::Daemon::Paths.new(@env).lock
    FileUtils.mkdir_p(File.dirname(lock))
    File.open(lock, File::RDWR | File::CREAT) do |f|
      f.flock(File::LOCK_EX)
      assert_nil machine.held
    end
  end
end
