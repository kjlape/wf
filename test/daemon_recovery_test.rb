# frozen_string_literal: true

require "test_helper"
require "support/acceptance"
require "rbconfig"
require "yaml"

# Cycle daemon 08: at start the daemon carries on the runs it held that were
# live when it went down. Each run is left stale by the acceptance harness
# (stop_after), its registry entry written by hand as an earlier daemon would
# have left it; the daemon's children are the fixture (wf with the fake
# adapter), and herdr is a stub.
class DaemonRecoveryTest < Minitest::Test
  include WfTestHelpers

  CHILD = File.expand_path("fixtures/wf-daemon-child", __dir__)
  RUN = AcceptanceRun::RUN

  SCRIPT_WF = <<~RUBY
    script :check, run: "true"

    workflow :fix do
      step :check, by: :check
    end
  RUBY

  AGENT_WF = <<~RUBY
    agent :dev, launch: "claude"

    workflow :fix do
      step :build, by: :dev, prompt: "Build it."
    end
  RUBY

  BUSY_DEV = { "dev" => { "status_after_launch" => "idle", "on_prompt" => [[{ "status" => "busy" }, { "wait" => 100 }]] } }.freeze

  def setup
    # A short prefix: a unix socket path is limited to 107 bytes.
    @tmp = File.realpath(Dir.mktmpdir("wfr"))
    @env = { "XDG_STATE_HOME" => File.join(@tmp, "s"), "XDG_CONFIG_HOME" => File.join(@tmp, "c"),
             "HOME" => @tmp, "PATH" => ENV.fetch("PATH"), "WF_TEST_FAKE_SCRIPT" => File.join(@tmp, "fake.yml"),
             **AcceptanceRun::GIT_ENV }
    @up = true
    @probes = 0
    @out = StringIO.new
    fake_script({})
  end

  def teardown
    @daemon&.stop
    @thread&.join(5)
    registry.all.filter_map { |e| e["pid"] }.each do |pid|
      Process.kill("KILL", -pid)
    rescue Errno::ESRCH, Errno::EPERM
      nil
    end
    registry.all.each do |e|
      Process.wait(e["pid"], Process::WNOHANG) if e["pid"]
    rescue Errno::ECHILD
      nil
    end
    FileUtils.rm_rf(@tmp)
  end

  def registry = Wf::Daemon::Registry.new(Wf::Daemon::Paths.new(@env).held_dir)

  # A run of workflow left stale in its own repository <name>/work, its
  # entry in the registry as the daemon that held it left it.
  def stale(name, workflow, stop_after, roles: {}, entry: true)
    dir = File.join(@tmp, name, "at")
    work = File.join(@tmp, name, "work")
    FileUtils.mkdir_p([dir, work])
    File.write(File.join(dir, "workflow.rb"), workflow)
    File.write(File.join(dir, "script.yml"), { "run" => { "workflow" => "fix", "request" => "do it" },
                                               "stop_after" => stop_after, "roles" => roles }.to_yaml)
    at = AcceptanceRun.new(dir, work).call { |a| a.resume_after_stop = false }
    Wf::Trust.from_env(@env).trust!(Wf::Loader.digest(workflow))
    put_entry(at, name) if entry
    at
  end

  def put_entry(at, name)
    pid = Process.spawn("true")
    Process.wait(pid)
    registry.put({ "run" => RUN, "root" => at.store.root, "dir" => at.tmp, "project" => name, "workflow" => "fix",
                   "env" => {}, "since" => "2026-12-05T08:00:00Z", "pid" => pid,
                   "log" => File.join(Wf::Daemon::Paths.new(@env).logs_dir, "#{name}.log") })
  end

  def fake_script(script) = File.write(@env["WF_TEST_FAKE_SCRIPT"], script.to_yaml)

  def start_daemon
    probe = lambda do |_env|
      @probes += 1
      raise Wf::Adapter::Error, "herdr: herdr not found on PATH" if @up == :missing

      @up
    end
    @daemon = Wf::Daemon.new(env: @env, out: @out, signals: [], wf_argv: [RbConfig.ruby, CHILD],
                             herdr_up: probe, herdr_poll: 0.01)
    @thread = Thread.new { @daemon.run }
    wait_for { Wf::Daemon::Client.running?(@env) }
  end

  def status = Wf::Daemon::Client.request(@env, { "op" => "status" })

  def wait_for(seconds = 15)
    deadline = Time.now + seconds
    until (got = yield)
      raise "timed out\n#{@out.string}\n#{Dir.glob(File.join(@tmp, "s", "wf", "daemon", "logs", "*")).map { |f| File.read(f) }.join}" if Time.now > deadline

      sleep 0.02
    end
    got
  end

  def state(at) = Wf::Signatures.project(at.events)
  def of_type(at, type) = at.events.select { |e| e["type"] == type }

  def test_a_run_stale_in_a_script_step_is_rerun_and_ends_done
    at = stale("a", SCRIPT_WF, { "type" => "script.started" })
    start_daemon
    wait_for { state(at).state == :done && registry.all.empty? }
    rec = of_type(at, "run.recovered")
    assert_equal [%w[check script]], rec.map { |e| e["payload"].values_at("step", "kind") }
    assert_equal true, rec.first["payload"]["rerun"]
    assert_equal 2, of_type(at, "script.started").size
    wait_for { @out.string.include?("recovered #{RUN}@a (script check)") }
    assert_includes @out.string, "recovering #{RUN}@a\n"
    assert_equal "up", status["herdr"]
  end

  def test_a_run_stale_in_an_agent_turn_adopts_the_tab_still_there
    at = stale("a", AGENT_WF, { "type" => "agent.signaled", "role" => "dev", "signal" => "busy" }, roles: BUSY_DEV)
    # herdr kept the tab; its agent, still at work, reports once a runner watches.
    agent = { "WF_STATE_DIR" => at.store.root, "WF_RUN" => RUN, "WF_ROLE" => "dev", "PATH" => ENV.fetch("PATH") }
    fake_script({ "open_tabs" => [{ "tab" => "fake-tab-1", "pane" => "fake-pane-1", "status" => "busy", "env" => agent,
                                    "queue" => [{ "post" => { "exit" => "done", "text" => "built" } }, { "status" => "idle" }] }] })
    start_daemon
    wait_for { state(at).state == :done && registry.all.empty? }
    rec = of_type(at, "run.recovered").first or flunk("no run.recovered")
    assert_equal ["build", "agent", false], rec["payload"].values_at("step", "kind", "rerun")
    assert_equal [false, true], of_type(at, "session.opened").map { |e| e["payload"]["adopted"] }
    assert_equal ["fake-tab-1"], of_type(at, "session.opened").map { |e| e["payload"]["tab_id"] }.uniq
    assert_equal 1, of_type(at, "turn.started").size
    wait_for { @out.string.include?("recovered #{RUN}@a (agent build)") }
  end

  def test_a_run_whose_worktree_is_gone_stays_stale_with_the_reason_and_the_others_still_recover
    gone = stale("a", "worktree\n#{SCRIPT_WF}", { "type" => "script.started" })
    path = gone.events.find { |e| e["type"] == "worktree.created" }["payload"]["path"]
    FileUtils.rm_rf(path)
    ok = stale("b", SCRIPT_WF, { "type" => "script.started" })
    start_daemon
    wait_for { state(ok).state == :done }
    wait_for { @out.string.include?("not recovered #{RUN}@a: ") }
    nr = of_type(gone, "run.not_resumed")
    assert_equal 1, nr.size
    assert_equal %w[daemon recover], nr.first["payload"].values_at("by", "cause")
    assert_match(/worktree #{Regexp.escape(path)} is gone/, nr.first["payload"]["reason"])
    assert state(gone).running?
    refute gone.store.live?(RUN)

    out = StringIO.new
    Wf::CLI.start(["inbox"], env: @env.merge("WF_STATE_DIR" => gone.store.root), cwd: gone.tmp, out: out,
                             err: StringIO.new, clock: Wf::Clock.new)
    assert_match(/stale/, out.string)
    assert_match(/not resumed: run #{RUN}'s worktree .* is gone/, out.string)
    # The recovered run's entry goes once its child is reaped; the other's stays for the next start.
    wait_for { registry.all.map { |e| e["root"] } == [gone.store.root] }
  end

  def test_paused_and_ended_entries_are_dropped_and_a_stale_run_it_did_not_hold_is_left_alone
    paused = stale("a", SCRIPT_WF, { "type" => "script.started" })
    paused.store.append(RUN, type: "run.paused", author: "runner",
                             payload: { "by" => "owner", "why" => nil, "stop" => "s-0001", "waiting" => nil })
    ended = stale("b", SCRIPT_WF, { "type" => "script.started" })
    ended.store.append(RUN, type: "run.ended", author: "runner", payload: { "cause" => "error", "rc" => 2 })
    other = stale("c", SCRIPT_WF, { "type" => "script.started" }, entry: false)
    before = [paused, ended, other].map { |a| a.events.size }
    start_daemon
    wait_for { @daemon.recovery&.done? }
    assert_empty registry.all
    assert_equal before, [paused, ended, other].map { |a| a.events.size }
    assert_equal 0, @probes, "no candidate: herdr is not waited for"
    refute_includes @out.string, "recovering"
  end

  def test_recovery_waits_for_herdr_and_status_answers_meanwhile
    at = stale("a", SCRIPT_WF, { "type" => "script.started" })
    entry = registry.all.first
    @up = false
    start_daemon
    wait_for { @probes >= 3 }
    assert_equal "waiting", status["herdr"]
    assert_equal [entry["pid"]], registry.all.map { |e| e["pid"] }, "nothing spawned"
    assert_empty of_type(at, "run.recovered")
    @up = true
    wait_for { state(at).state == :done }
    assert_equal "up", status["herdr"]
  end

  def test_without_herdr_recovery_goes_on_and_status_says_unknown
    at = stale("a", SCRIPT_WF, { "type" => "script.started" })
    @up = :missing
    start_daemon
    wait_for { state(at).state == :done }
    assert_equal 1, @probes
    assert_equal "unknown", status["herdr"]
  end
  # Done when: a daemon's child killed mid-script, and a new daemon recovers
  # it from the entry the first daemon wrote.
  def test_a_child_killed_mid_script_is_recovered_by_the_next_daemon
    repo = File.join(@tmp, "notes")
    FileUtils.mkdir_p(repo)
    source = <<~RUBY
      script :slow, run: "test -f once && exit 0; touch once; echo $$ > slow.pid; exec sleep 30"

      workflow :fix do
        step :slow, by: :slow
      end
    RUBY
    File.write(File.join(repo, "workflow.rb"), source)
    [%w[init --quiet], %w[add -A], %w[commit --quiet -m init]].each do |args|
      system(AcceptanceRun::GIT_ENV, "git", "-C", repo, *args, exception: true)
    end
    Wf::Trust.from_env(@env).trust!(Wf::Loader.digest(source))
    start_daemon
    out = StringIO.new
    code = Wf::CLI.start(%w[run fix --background x], env: @env, cwd: repo, out: out, err: out, clock: Wf::FakeClock.new)
    assert_equal 0, code, out.string
    run = out.string[/(r-\h+) started/, 1]
    pid = registry.all.first["pid"]
    wait_for { File.exist?(File.join(repo, "slow.pid")) }
    sleeper = File.read(File.join(repo, "slow.pid")).to_i
    Process.kill("KILL", -pid)
    wait_for { registry.all.first["pid"] == pid && !Wf::Store.new(registry.all.first["root"], clock: Wf::Clock.new).live?(run) }
    @daemon.stop
    @thread.join(5)
    begin
      Process.kill("KILL", sleeper)
    rescue Errno::ESRCH
      nil
    end

    start_daemon
    st = Wf::Store.new(Wf::Project.resolve(cwd: repo, env: @env).state_root, clock: Wf::Clock.new)
    wait_for { Wf::Signatures.project(st.events(run)).state == :done && registry.all.empty? }
    rec = st.events(run).find { |e| e["type"] == "run.recovered" } or flunk("no run.recovered")
    assert_equal ["slow", "script", true], rec["payload"].values_at("step", "kind", "rerun")
    assert_equal 2, st.events(run).count { |e| e["type"] == "script.started" }
  end
  def test_a_run_whose_directory_is_gone_is_recorded_by_the_daemon
    at = stale("a", SCRIPT_WF, { "type" => "script.started" })
    key = registry.all.first["key"]
    registry.update(key, dir: File.join(@tmp, "gone"))
    start_daemon
    wait_for { @daemon.recovery.done? }
    reasons = of_type(at, "run.not_resumed").map { |e| e["payload"]["reason"] }
    assert_equal 1, reasons.size
    assert_match(/could not start .*No such file or directory/, reasons.first)
    assert_match(/not recovered #{RUN}@a: could not start/, @out.string)
    assert_equal [key], registry.all.map { |e| e["key"] }
  end
end
