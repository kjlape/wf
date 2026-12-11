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

  TMUX_AGENT_WF = "mux :tmux\n#{AGENT_WF}".freeze

  # A multiplexer without :restore, registered as tmux for a test.
  class NoRestoreMux < Wf::Adapter
    def initialize(**) = super()
  end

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

  # A run of AGENT_WF left stale in its agent's turn, the agent's tab still
  # there (herdr kept it), its agent reporting once a runner watches.
  def stale_agent(name, workflow = AGENT_WF)
    at = stale(name, workflow, { "type" => "agent.signaled", "role" => "dev", "signal" => "busy" }, roles: BUSY_DEV)
    agent = { "WF_STATE_DIR" => at.store.root, "WF_RUN" => RUN, "WF_ROLE" => "dev", "PATH" => ENV.fetch("PATH") }
    fake_script({ "open_tabs" => [{ "tab" => "fake-tab-1", "pane" => "fake-pane-1", "status" => "busy", "env" => agent,
                                    "queue" => [{ "post" => { "exit" => "done", "text" => "built" } }, { "status" => "idle" }] }] })
    at
  end

  # wait: until the daemon answers (false when the test may stop it first).
  # Yields its children before it runs.
  def start_daemon(wait: true, herdr_wait: 30, herdr_ttl: 5)
    probe = lambda do |_env|
      @probes += 1
      raise Wf::Adapter::Missing, "herdr: herdr not found on PATH" if @up == :missing
      raise Wf::Adapter::Error, "herdr: status: unexpected answer" if @up == :garbled

      @up
    end
    @daemon = Wf::Daemon.new(env: @env, out: @out, signals: [], wf_argv: [RbConfig.ruby, CHILD],
                             herdr_up: probe, mux_poll: 0.01, mux_wait: herdr_wait, mux_ttl: herdr_ttl)
    yield @daemon.children if block_given?
    @thread = Thread.new { @daemon.run }
    wait_for { Wf::Daemon::Client.running?(@env) } if wait
  end

  def status = Wf::Daemon::Client.request(@env, { "op" => "status" })

  # Muxes::KINDS[kind] is adapter for the block.
  def with_kind(kind, adapter)
    original = Wf::Muxes::KINDS.fetch(kind)
    Wf::Muxes::KINDS[kind] = adapter
    yield
  ensure
    Wf::Muxes::KINDS[kind] = original
  end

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
    assert_equal "unknown", @daemon.recovery.herdr, "a workflow without agents needs no herdr"
    assert_equal "up", status["herdr"], "recovery did not ask herdr, so status does"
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
    assert_equal ["fake-tab-1"], of_type(at, "session.opened").map { |e| e["payload"]["window_id"] }.uniq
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
    # The recovered run's entry goes once its child is reaped; the refused
    # one's goes at once: it is the owner's to resume or clean.
    wait_for { registry.all.empty? }

    # The next start has nothing to retry: the refusal is recorded once.
    @daemon.stop
    @thread.join(5)
    start_daemon
    wait_for { @daemon.recovery.done? }
    assert_equal 1, of_type(gone, "run.not_resumed").size
    refute_match(/recovering #{RUN}@a\n.*recovering #{RUN}@a\n/m, @out.string)
  end

  # herdr not reachable is the machine's trouble, not the run's: a refusal
  # then keeps the entry, so a start with herdr back recovers the run.
  def test_a_refusal_from_herdr_while_it_is_not_installed_keeps_the_entry
    at = stale_agent("a")
    fake = YAML.safe_load_file(@env["WF_TEST_FAKE_SCRIPT"])
    fake_script(fake.merge("bind_error" => "herdr: herdr not found on PATH"))
    entry = registry.all.first
    @up = :missing
    start_daemon
    wait_for { @daemon.recovery.done? }
    assert_equal ["herdr: herdr not found on PATH"], of_type(at, "run.not_resumed").map { |e| e["payload"]["reason"] }
    assert_equal [entry["key"]], registry.all.map { |e| e["key"] }
  end

  # herdr not installed is not every refusal's cause: one that is the run's
  # own (its worktree gone) is recorded once and its entry dropped, so it is
  # not retried on every start.
  def test_without_herdr_a_refusal_that_is_the_runs_own_drops_the_entry
    gone = stale_agent("a", "worktree\n#{AGENT_WF}")
    FileUtils.rm_rf(gone.events.find { |e| e["type"] == "worktree.created" }["payload"]["path"])
    @up = :missing
    start_daemon
    wait_for { @daemon.recovery.done? }
    assert_equal 1, of_type(gone, "run.not_resumed").size
    wait_for { registry.all.empty? }
  end

  # herdr there but answering what wf can't read: not worth a wait, but the
  # machine's trouble, so the runs that need it are held.
  def test_a_herdr_answer_wf_cannot_read_holds_the_runs_that_need_it
    at = stale_agent("a")
    entry = registry.all.first
    @up = :garbled
    start_daemon
    wait_for { @daemon.recovery.done? }
    assert_equal "unreachable", status["herdr"]
    assert_empty of_type(at, "run.recovered")
    reasons = of_type(at, "run.not_resumed").map { |e| e["payload"]["reason"] }
    assert_equal ["herdr answered what wf can't read (herdr: status: unexpected answer); " \
                  "once it answers: wf resume #{RUN} --background"], reasons
    refute_match(/did not answer within/, @out.string)
    assert_equal [entry["key"]], registry.all.map { |e| e["key"] }
  end

  # The daemon holds the run's lock to record why it is held. A tick's reap
  # meanwhile must not take that for a runner that has the run now, and drop
  # the entry the next start recovers it by.
  def test_a_tick_while_a_held_run_is_recorded_keeps_its_entry
    at = stale_agent("a")
    entry = registry.all.first
    @up = :garbled
    daemon = -> { @daemon }
    ticking = Module.new do
      define_method(:hold_run) do |run, **opts, &block|
        super(run, **opts) do
          # A reap that is not kept out ends well within this.
          Thread.new { daemon.call.children.reap }.join(0.3)
          block.call
        end
      end
    end
    start_daemon { |children| children.define_singleton_method(:store) { |root| super(root).extend(ticking) } }
    wait_for { @daemon.recovery.done? }
    assert_equal 1, of_type(at, "run.not_resumed").size
    assert_equal [entry["key"]], registry.all.map { |e| e["key"] }
  end

  # No start in time is not a refusal (the run's own trouble): the entry stays.
  def test_a_resume_that_does_not_start_in_time_keeps_the_entry
    at = stale("a", SCRIPT_WF, { "type" => "script.started" })
    entry = registry.all.first
    slow = lambda do |_daemon, _request|
      { "ok" => false, "error" => "wf: run #{RUN} did not start within 30 s and was stopped; see x.log" }
    end
    original = Wf::Daemon::Server::OPS["resume"]
    Wf::Daemon::Server::OPS["resume"] = slow
    start_daemon
    wait_for { @daemon.recovery.done? }
    assert_equal [entry["key"]], registry.all.map { |e| e["key"] }
    assert_empty of_type(at, "run.not_resumed")
  ensure
    Wf::Daemon::Server::OPS["resume"] = original if original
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
    assert_equal "unknown", @daemon.recovery.herdr, "no candidate: herdr is not waited for"
    refute_includes @out.string, "recovering"
  end

  def test_recovery_waits_for_herdr_and_status_answers_meanwhile
    at = stale_agent("a")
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

  # A run whose workflow has no agent does not wait for herdr: it is
  # recovered while a run that needs herdr still waits for it.
  def test_a_run_without_agents_is_recovered_while_herdr_is_down
    agent = stale_agent("a")
    script = stale("b", SCRIPT_WF, { "type" => "script.started" })
    @up = false
    start_daemon
    wait_for { state(script).state == :done }
    wait_for { status["herdr"] == "waiting" }
    assert_empty of_type(agent, "run.recovered")
    assert_empty of_type(agent, "run.not_resumed")
  end

  # Cycle multiplexers 04 (D19): recovery waits only on multiplexers with
  # :restore. A tmux run is resumed at once, while a herdr run in the same
  # registry still waits for herdr.
  def test_a_tmux_run_is_recovered_while_a_herdr_run_still_waits
    with_kind(:tmux, NoRestoreMux) do
      herdr = stale_agent("a")
      tmux = stale_agent("b", TMUX_AGENT_WF)
      @up = false
      start_daemon
      wait_for { state(tmux).state == :done }
      answer = wait_for { (a = status)["herdr"] == "waiting" && a }
      assert_equal "waiting", answer["herdr"]
      assert_equal "waiting", answer["muxes"]["herdr"]
      refute_equal "waiting", answer["muxes"]["tmux"], "nobody waits for tmux"
      assert_empty of_type(herdr, "run.recovered")
      assert_empty of_type(herdr, "run.not_resumed")
      assert_equal "unknown", @daemon.recovery.state(:tmux)
    end
  end

  # A run whose multiplexer has no adapter yet is not waited for either: its
  # resume is refused, recorded as run.not_resumed, and its entry dropped,
  # as any refusal that is the run's own.
  def test_a_run_whose_mux_is_not_built_is_resumed_and_refused
    with_kind(:tmux, nil) do
      stale_agent("a")
      tmux = stale_agent("b", TMUX_AGENT_WF)
      fake = YAML.safe_load_file(@env["WF_TEST_FAKE_SCRIPT"])
      fake_script(fake.merge("bind_error" => "wf: workflow.rb:1: mux :tmux is not built yet (known: :herdr)"))
      @up = false
      start_daemon
      wait_for { of_type(tmux, "run.not_resumed").any? }
      assert_match(/mux :tmux is not built yet/, of_type(tmux, "run.not_resumed").first["payload"]["reason"])
      wait_for { status["herdr"] == "waiting" } # the herdr run still waits
      wait_for { registry.all.none? { |e| e["project"] == "b" } }
      assert(registry.all.any? { |e| e["project"] == "a" })
    end
  end

  # Recovery gave up on herdr and held the run; herdr comes up later. Status
  # says so (it asks herdr unless recovery is waiting), while recovery's own
  # state, which held the run, stays as it was.
  def test_status_says_up_once_herdr_comes_up_after_recovery_gave_up
    agent = stale_agent("a")
    @up = false
    start_daemon(herdr_wait: 0.2, herdr_ttl: 0)
    wait_for { @daemon.recovery.done? }
    assert_equal "unreachable", status["herdr"]
    @up = true
    assert_equal "up", status["herdr"]
    assert_equal "unreachable", @daemon.recovery.herdr
    assert_empty of_type(agent, "run.recovered")
  end

  # Recovery's polls are the probe's answers too: herdr up for recovery is
  # up for status at once, not an older probe's answer. (An answer is kept
  # here for longer than the resume can take.)
  def test_status_follows_recoverys_latest_answer
    at = stale_agent("a")
    @up = false
    start_daemon(herdr_ttl: 3600)
    wait_for { status["herdr"] == "waiting" }
    @up = true
    wait_for { state(at).state == :done }
    probes = @probes
    assert_equal "up", status["herdr"]
    assert_equal probes, @probes, "recovery's answer is fresh: status does not ask again"
  end

  # The wait is bounded: herdr still down after it, a run that needs herdr
  # is held, recorded as herdr unreachable, its entry kept for the next start.
  def test_a_run_that_needs_herdr_is_held_once_the_wait_runs_out
    agent = stale_agent("a")
    key = registry.all.first["key"]
    @up = false
    start_daemon(herdr_wait: 0.2)
    wait_for { @daemon.recovery.done? }
    assert_equal "unreachable", status["herdr"]
    assert_empty of_type(agent, "run.recovered")
    reasons = of_type(agent, "run.not_resumed").map { |e| e["payload"]["reason"] }
    assert_equal 1, reasons.size
    assert_match(/herdr did not answer/, reasons.first)
    assert_equal [key], registry.all.map { |e| e["key"] }
    assert_match(/not recovered #{RUN}@a: herdr did not answer/, @out.string)
  end

  def test_without_herdr_recovery_goes_on_and_status_says_not_installed
    at = stale_agent("a")
    @up = :missing
    start_daemon
    wait_for { state(at).state == :done }
    assert_equal "unknown", @daemon.recovery.herdr, "recovery asked once and went on"
    assert_equal "not installed", status["herdr"]
  end

  # Done when: a daemon's child killed mid-script, and a new daemon recovers
  # it from the entry the first daemon wrote.
  def test_a_child_killed_mid_script_is_recovered_by_the_next_daemon
    repo = File.join(@tmp, "notes")
    FileUtils.mkdir_p(repo)
    source = <<~RUBY
      script :slow, run: "test -f once && exit 0; touch once; echo $$ > pid && mv pid slow.pid; exec sleep 30"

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
    assert_empty registry.all, "dropped: the owner's to resume or clean"
  end

  # Slices 08 and 09 together: recovery resumes through the resume op
  # directly, not Server#answer, so a graceful stop's refusal doesn't reach
  # it; it checks the stop itself before each candidate.

  # Wraps the resume op for this test: before (or after) each call, block.
  def around_resume(before: nil, after: nil)
    original = Wf::Daemon::Server::OPS["resume"]
    Wf::Daemon::Server::OPS["resume"] = lambda do |daemon, request|
      before&.call(request)
      original.call(daemon, request).tap { after&.call(request) }
    end
    yield
  ensure
    Wf::Daemon::Server::OPS["resume"] = original
  end

  # As `wf daemon stop` does: the stop request, then the stop op.
  def request_stop(why: "kernel update")
    id = Wf::Daemon::StopFlag.new(@env).write!(why: why)[:id]
    @daemon.request_stop(id: id, why: why)
  end

  def test_a_stop_during_recovery_starts_no_further_resume_and_leaves_the_rest_in_the_registry
    a = stale("a", SCRIPT_WF, { "type" => "script.started" })
    b = stale("b", SCRIPT_WF, { "type" => "script.started" })
    around_resume(after: ->(_) { request_stop }) do
      start_daemon(wait: false)
      assert_equal 0, @thread.join(15)&.value, @out.string
    end
    resumed, left = [a, b].partition { |at| of_type(at, "run.recovered").any? }
    assert_equal 1, resumed.size, @out.string
    assert_empty of_type(left.first, "run.not_resumed")
    assert_equal [left.first.store.root], registry.all.map { |e| e["root"] }, "left for the next start"
    assert_equal 1, @out.string.scan("recovering ").size
  end

  def test_a_stop_while_a_recovery_resume_is_under_way_waits_for_it
    at = stale("a", SCRIPT_WF, { "type" => "script.started" })
    alive = nil
    pause = lambda do |_|
      @daemon.request_stop(id: "s-0001", why: nil)
      # Each answer is a pass of the loop, which ends once drained: the second
      # comes after a pass that saw the stop and no child yet, so kept serving.
      2.times { Wf::Daemon::Client.request(@env, { "op" => "status" }, timeout: 5) }
      alive = @thread.alive?
    end
    around_resume(before: pause) do
      start_daemon(wait: false)
      assert_equal 0, @thread.join(15)&.value, @out.string
    end
    assert alive, "the daemon exited while recovery was starting a run"
    assert_equal :done, state(at).state
    assert_empty registry.all
  end

  def test_a_stop_while_recovery_waits_for_herdr_ends_the_wait_and_keeps_the_entry
    at = stale_agent("a")
    entry = registry.all.first
    @up = false
    start_daemon
    wait_for { @probes >= 3 }
    assert_equal true, Wf::Daemon::Client.request(@env, { "op" => "stop", "id" => "s-0001", "why" => nil })["ok"]
    assert_equal 0, @thread.join(5)&.value, @out.string
    assert_equal [entry], registry.all
    assert_empty of_type(at, "run.recovered")
    assert_empty of_type(at, "run.not_resumed")
  end
end
