# frozen_string_literal: true

require "test_helper"
require "rbconfig"

# Trust and step hooks 09: the daemon starts the runs whose workflow was
# trusted since they were refused, and its child runs only the code trusted.
class DaemonWaitingTest < Minitest::Test
  include WfTestHelpers

  FAKE = File.expand_path("fixtures/wf-hook-fake", __dir__)
  CHILD = File.expand_path("fixtures/wf-daemon-child", __dir__)
  WORKFLOW = <<~RUBY
    script :prep, run: "env > prep.env"
    workflow(:fix) { step :prep, by: :prep }
  RUBY
  MARK = %(File.write(File.join(__dir__, "evaluated"), "x")\n)

  def setup
    # A short prefix: a unix socket path is limited to 107 bytes.
    @tmp = File.realpath(Dir.mktmpdir("wfw"))
    @env = { "XDG_STATE_HOME" => File.join(@tmp, "s"), "XDG_CONFIG_HOME" => File.join(@tmp, "c"),
             "HOME" => @tmp, "PATH" => ENV.fetch("PATH"), "ASKED_FROM" => "the daemon" }
    Wf::OwnerKey.init!(Wf::OwnerKey.dir(@env))
    FileUtils.mkdir_p(File.join(@tmp, "c", "wf"))
    File.write(Wf::Config.path(@env), %([hooks.github]\nadapter = "a"\nwhitelist = ["o"]\nsends = ["trust"]\n))
    @repo = File.join(@tmp, "notes")
    FileUtils.mkdir_p(@repo)
    source(WORKFLOW)
    @out = StringIO.new
  end

  def teardown
    @loop&.stop
    stop_daemon
    @lock&.close
    FileUtils.rm_rf(@tmp)
  end

  def source(text) = File.write(File.join(@repo, "workflow.rb"), @source = text)
  def digest(text = @source) = Wf::Loader.digest(text)
  def trust(text = @source) = Wf::Trust.from_env(@env).trust!(digest(text))

  def start_daemon
    @daemon = Wf::Daemon.new(env: @env, out: @out, signals: [], wf_argv: [RbConfig.ruby, CHILD])
    @thread = Thread.new { @daemon.run }
    wait_for { Wf::Daemon::Client.running?(@env) }
  end

  def stop_daemon
    @daemon&.stop
    @thread&.join(5)
  end

  def wf(*args, env: {})
    out = StringIO.new
    err = StringIO.new
    code = Wf::CLI.start(args, env: @env.merge(env), cwd: @repo, out: out, err: err)
    [code, out.string, err.string]
  end

  def wait_for(seconds = 10)
    deadline = Time.now + seconds
    until (got = yield)
      raise "timed out\n#{@out.string}" if Time.now > deadline

      sleep 0.02
    end
    got
  end

  def waiting = Wf::Waiting.new(@env, clock: Wf::Clock.new)
  def runs = waiting.requests.flat_map { |r| r["runs"] }
  def store = Wf::Store.new(Wf::Project.resolve(cwd: @repo, env: @env).state_root, clock: Wf::Clock.new)
  def log(run) = store.events(run)
  def done?(run) = Wf::Signatures.project(log(run)).state == :done
  def lines = @out.string.lines.map(&:chomp).reject { |l| l.start_with?("wf: hooks: ") }

  def keep(request = "x", dir: @repo, **over)
    waiting.keep(root: File.join(@repo, ".wf"), project: "notes", dir: dir, workflow: "fix", request: request, inputs: {},
                 bundle: Wf::Bundle.new("workflow.rb" => @source), **over)
  end

  def start_op(**over)
    Wf::Daemon::Client.request(@env, { "op" => "start", "root" => File.join(@repo, ".wf"), "dir" => @repo, "workflow" => "fix",
                                       "request" => "x", "env" => {}, **over.transform_keys(&:to_s) })
  end

  def test_a_daemon_that_comes_up_starts_what_was_trusted_without_it
    wf("run", "fix", "--input", "pr=42", "add a button", env: { "ASKED_FROM" => "a terminal" })
    assert_equal ["waiting"], runs.map { |r| r["state"] }
    trust
    start_daemon
    run = wait_for { runs.first["run"] }
    wait_for { done?(run) }
    wait_for { lines.any? }
    assert_equal ["wf: #{run} started in the daemon (notes, fix)"], lines
    stop_daemon

    # The daemon's own environment, and nothing of the approval's.
    env = File.readlines(File.join(@repo, "prep.env"), chomp: true)
    assert_includes env, "ASKED_FROM=the daemon"
    assert_empty env.grep(/\AWF_(EXPECT|WAITING)/)
    assert_equal "#{waiting.requests[0]["id"]}/w-1", log(run).find { |e| e["type"] == "run.started" }["payload"]["waiting"]

    # A daemon that comes up again starts nothing more.
    start_daemon
    wait_for { @daemon.waiting.passes.positive? }
    assert_equal [run], store.runs
    stop_daemon

    # Nor one that finds what was kept as it was before it started.
    waiting.change do |requests|
      requests[0].merge!("ended" => nil, "ended_at" => nil)
      requests[0]["runs"][0].merge!("state" => "waiting", "run" => nil)
    end
    start_daemon
    wait_for { @daemon.waiting.passes.positive? }
    assert_equal [[run], [run]], [store.runs, runs.map { |r| r["run"] }]
    assert_equal 1, lines.size
  end

  # Trust and step hooks 14, with an adapter that's a program: refused, asked
  # about, a 👍 there, run.
  def test_a_thumbs_up_on_the_request_starts_the_run
    File.write(Wf::Config.path(@env), %([hooks.fake]\nadapter = "#{FAKE}"\nwhitelist = ["octocat"]\nsends = ["trust"]\n))
    @env.merge!("WF_HOOK_FAKE_LOG" => calls = File.join(@tmp, "calls"), "WF_HOOK_FAKE_SCRIPT" => script = File.join(@tmp, "script"))
    posts = { "item" => "f1", "react" => "f2" }
    File.write(script, JSON.generate("forward" => { "ref" => "1", "url" => "u", "posts" => posts, "parts" => 1 }))
    wf("run", "fix", "add a button")
    assert_equal [0, "fake  forwarded 1\n", ""], wf("hooks", "poll")

    on = { "key" => "#{waiting.requests[0]["id"]}@notes", "at" => "2026-12-11T09:00:00Z" }
    signals = [{ **on, "kind" => "comment", "id" => "r", "author" => "wf-bot", "text" => "React here", "react" => true },
               { **on, "kind" => "thumbs_up", "comment_id" => "r", "by" => "octocat" }]
    File.write(script, JSON.generate("poll" => { "signals" => signals, "posts" => { on["key"] => posts } }))
    assert_equal [0, "fake  forwarded 0, held 1\n", ""], wf("hooks", "poll"), "there is no daemon"
    refute Wf::Trust.from_env(@env).trusted?(digest)

    start_daemon
    said = wait_for { File.readlines(calls, encoding: "UTF-8").map { |l| JSON.parse(l) }.find { |c| c["verb"] == "close" } }
    run = runs.first["run"]
    assert_equal "Approved via fake (octocat). Started run #{run}.", said["outcome"]["text"]
    wait_for { done?(run) }
    assert_equal "add a button", store.blob(log(run).find { |e| e["type"] == "run.started" }["payload"]["request_ref"])
  end

  def test_the_request_and_inputs_reach_the_run_unchanged
    request = %(--background "quoted" $(id) `id`\n  --input a=b é \u{1F44D} 'x' \\)
    inputs = { "pr" => "42", "note" => " --background; a=b\nc é" }
    trust
    start_daemon
    @daemon.waiting.stop
    keep(request.delete_prefix("--background ").prepend("do: "), inputs: inputs)
    outcome = Wf::Waiting::Start.new(@env, clock: Wf::Clock.new).call(digest).fetch(0)
    assert_equal :started, outcome.state, outcome.why
    wait_for { done?(outcome.run) }
    started = log(outcome.run).find { |e| e["type"] == "run.started" }["payload"]
    assert_equal ["do: #{request.delete_prefix("--background ")}", inputs],
                 [store.blob(started["request_ref"]).dup.force_encoding("UTF-8"), started["inputs"]]
  end

  def test_the_child_refuses_when_the_file_changed_to_other_trusted_code
    approved = digest
    source(MARK + WORKFLOW)
    trust
    start_daemon
    answer = start_op(digest: approved)
    assert_equal [false, "wf: workflow.rb changed before this run started"], answer.values_at("ok", "error")
    assert_empty store.runs
    refute File.exist?(File.join(@repo, "evaluated")), "the other code was evaluated"

    assert_equal true, start_op(digest: digest)["ok"]
    waiting = { waiting: "trust-0123456789abcdef/w-1", digest: digest }
    assert_equal true, start_op(op: "start_waiting", **waiting)["ok"]
    [{ digest: nil }, { waiting: nil }, { waiting: "w-1" }, { waiting: "trust-0123456789abcdef/w-1\n" }].each do |wrong|
      assert_equal [false, "start_waiting: digest and waiting are required"],
                   start_op(op: "start_waiting", **waiting, **wrong).values_at("ok", "error")
    end
    assert_equal true, start_op["ok"], "and without one, whatever is trusted"
    assert_equal [false, "start: digest must be a sha256 digest"], start_op(digest: "x").values_at("ok", "error")
  end

  # Between the look at the file and the start of the run.
  def test_a_file_changed_at_the_last_moment_is_not_run
    start_daemon
    @daemon.waiting.stop
    keep
    trust
    approved = digest
    ask = lambda do |request|
      source(MARK + WORKFLOW)
      Wf::Daemon::Client.request(@env, request)
    end
    outcome = Wf::Waiting::Start.new(@env, clock: Wf::Clock.new, ask: ask).call(approved).fetch(0)
    assert_equal :failed, outcome.state
    assert_match(/\Aworkflow.rb is not trusted \(sha256 #{digest}/, outcome.why)
    assert_empty store.runs
    refute File.exist?(File.join(@repo, "evaluated"))
    # The run is asked about again, for the code there is now.
    assert_equal [[approved, "failed"], [digest, "waiting"]],
                 waiting.requests.map { |r| [r["digest"], r["runs"][0]["state"]] }
  end

  def test_a_stopping_daemon_starts_none
    keep
    trust
    @stub = daemon_stub
    @stub.stop_request = { "id" => "s-1" }
    start_loop
    assert_equal 1, @asked.pop(timeout: 5), "it looks again soon"
    @stub.stop_request = nil
    Wf::Daemon::StopFlag.new(@env).write!(why: "kernel update")
    look_again
    assert_equal ["waiting"], runs.map { |r| r["state"] }

    # Asked to stop between marking the run and starting it.
    Wf::Daemon::StopFlag.new(@env).clear!
    @stub.stops_when_asked = true
    look_again
    assert_equal ["waiting"], runs.map { |r| r["state"] }
    assert_empty lines
  end

  def test_nothing_is_started_until_recovery_is_done
    keep
    @stub = daemon_stub
    @stub.recovery = Struct.new(:done?).new(false)
    trust
    start_loop
    assert_equal 1, @asked.pop(timeout: 5)
    assert_equal ["waiting"], runs.map { |r| r["state"] }
    @stub.recovery = Struct.new(:done?).new(true)
    assert_equal 30, look_again
    assert_equal ["failed"], runs.map { |r| r["state"] }, "it was tried: the stub starts nothing"
    assert_match(/\Awf: may have started \(notes, fix "x"\): /, lines.join)
  end

  def test_a_run_left_starting_by_a_daemon_that_died_is_never_started
    keep
    trust
    waiting.change { |requests| requests[0]["runs"][0]["state"] = "starting" }
    start_daemon
    wait_for { runs.first["state"] == "failed" }
    assert_equal "wf stopped while it was starting", runs.first["why"]
    assert_equal [%(wf: may have started (notes, fix "x"): wf stopped while it was starting)], wait_for { lines if lines.any? }
    assert_empty store.runs
  end

  def test_an_error_is_logged_once_and_looked_past
    keep
    trust
    @stub = daemon_stub
    @stub.recovery = Struct.new(:done?).new(true)
    File.write(Wf::Config.path(@env), "nonsense\n")
    start_loop
    assert_equal 30, @asked.pop(timeout: 5)
    look_again
    assert_equal 1, lines.size
    assert_match(/\Awf: waiting runs: .*config.toml/, lines.first)
    assert_equal ["waiting"], runs.map { |r| r["state"] }
  end

  # A daemon as the loop sees one, whose children can't start.
  Stub = Struct.new(:env, :clock, :recovery, :stop_request, :stops_when_asked) do
    def stopping? = false
    def stopping_error = Wf::Daemon::STOPPING

    def children
      raise "no children here"
    end
  end

  def daemon_stub
    path = Wf::Daemon::Paths.new(@env).lock
    FileUtils.mkdir_p(File.dirname(path))
    @lock = File.open(path, File::RDWR | File::CREAT).tap { |f| f.flock(File::LOCK_EX) }
    stub = Stub.new(@env, Wf::Clock.new, Struct.new(:done?).new(true))
    starting = -> { runs.any? { |r| r["state"] == "starting" } }
    stub.define_singleton_method(:stop_request) { stops_when_asked && starting.call ? { "id" => "s-2" } : super() }
    stub
  end

  def start_loop
    @asked = asked = Queue.new
    @go = go = Queue.new
    sleeper = Object.new
    sleeper.define_singleton_method(:sleep) { |s| (asked << s) && go.pop }
    sleeper.define_singleton_method(:wake) { go.close }
    @loop = Wf::Daemon::WaitingLoop.new(@stub, out: @out, sleeper: sleeper)
    @loop.start
  end

  def look_again
    @go << true
    @asked.pop(timeout: 5)
  end
end
