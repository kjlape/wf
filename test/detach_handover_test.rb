# frozen_string_literal: true

require "test_helper"
require "open3"
require "rbconfig"
require "yaml"

# Cycle detach 02: `wf detach <run>` on a terminal run between steps or
# waiting on the owner hands it to the daemon (overview Q1, Q2, Q3, Q6). The
# terminal's runner is a process this test spawns (the wf-terminal-run
# fixture), and the daemon runs in a thread with the wf-daemon-child
# fixture, under a temp XDG_STATE_HOME. Every process signalled is one this
# test spawned, and each is killed in teardown.
class DetachHandoverTest < Minitest::Test
  include WfTestHelpers

  CHILD = File.expand_path("fixtures/wf-daemon-child", __dir__)
  TERMINAL = File.expand_path("fixtures/wf-terminal-run", __dir__)
  GIT_ENV = { "GIT_AUTHOR_NAME" => "t", "GIT_AUTHOR_EMAIL" => "t@example.invalid",
              "GIT_COMMITTER_NAME" => "t", "GIT_COMMITTER_EMAIL" => "t@example.invalid" }.freeze

  WORKFLOW = <<~RUBY
    human :owner
    agent :dev, launch: "claude"
    script :work, run: 'until [ -f "$HOME/release" ]; do sleep 0.02; done'
    script :finish, run: "true"

    workflow :fix do
      step :approve, by: :owner, prompt: "Ship it?"
      step :finish, by: :finish
    end

    workflow :build do
      step :build, by: :dev, prompt: "Build it."
      step :finish, by: :finish
    end

    workflow :between do
      step :work, by: :work
      step :approve, by: :owner, prompt: "Ship it?"
      step :finish, by: :finish
    end
  RUBY

  def setup
    # A short prefix: a unix socket path is limited to 107 bytes.
    @tmp = File.realpath(Dir.mktmpdir("wfd"))
    @env = { "XDG_STATE_HOME" => File.join(@tmp, "s"), "XDG_CONFIG_HOME" => File.join(@tmp, "c"),
             "HOME" => @tmp, "PATH" => ENV.fetch("PATH"), "HERDR_BIN_PATH" => NO_HERDR, **GIT_ENV }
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
    @daemon&.stop
    @thread&.join(5)
    pids = @pids + registry.all.filter_map { |e| e["pid"] }
    pids.uniq.each do |pid|
      Process.kill("KILL", -pid)
    rescue Errno::ESRCH, Errno::EPERM
      nil
    end
    pids.each do |pid|
      Process.wait(pid)
    rescue Errno::ECHILD
      nil
    end
    FileUtils.rm_rf(@tmp)
  end

  def git(*args)
    _, err, st = Open3.capture3(GIT_ENV, "git", "-C", @repo, *args)
    raise err unless st.success?
  end

  # The daemon in a thread. Each child it spawns is checked first: nobody
  # holds the run's lock by then, so the terminal's runner has let it go.
  def start_daemon
    @daemon = Wf::Daemon.new(env: @env, out: StringIO.new, signals: [], wf_argv: [RbConfig.ruby, CHILD])
    @held_at_spawn = []
    spawner = @daemon.children.instance_variable_get(:@spawner)
    held = @held_at_spawn
    st = store
    spawner.define_singleton_method(:spawn) do |argv, **opts|
      held << st.live?(argv[1])
      super(argv, **opts)
    end
    @thread = Thread.new { @daemon.run }
    wait_for { Wf::Daemon::Client.running?(@env) }
  end

  def wait_for(seconds = 20)
    deadline = Time.now + seconds
    until (got = yield)
      raise "timed out" if Time.now > deadline

      sleep 0.02
    end
    got
  end

  def registry = Wf::Daemon::Registry.new(Wf::Daemon::Paths.new(@env).held_dir)
  def store = Wf::Store.new(Wf::Project.resolve(cwd: @repo, env: @env).state_root, clock: Wf::Clock.new)
  def events(run) = store.events(run)
  def types(run) = events(run).map { |e| e["type"] }
  def state(run) = Wf::Signatures.project(events(run))
  def err_log = File.join(@tmp, "terminal.err")

  # A terminal `wf run <workflow>` in its own process group; returns [pid,
  # run] once the run's log has until_type.
  def terminal_run(workflow, until_type)
    before = store.runs
    pid = Process.spawn(@env.merge("WF_TEST_DETACH_SEEN" => File.join(@tmp, "seen")), RbConfig.ruby, TERMINAL,
                        @repo, "run", workflow, "go", pgroup: true, unsetenv_others: true, in: File::NULL,
                                                      out: File.join(@tmp, "terminal.out"), err: err_log)
    @pids << pid
    run = nil
    wait_for do
      raise "wf run exited: #{File.read(err_log)}" if Process.wait(pid, Process::WNOHANG)

      run ||= (store.runs - before).find { |r| File.exist?(store.events_path(r)) }
      run && types(run).include?(until_type)
    end
    [pid, run]
  end

  def exit_status(pid)
    _, status = Process.wait2(pid)
    @pids.delete(pid)
    status
  end

  def detach(run)
    out = StringIO.new
    err = StringIO.new
    code = Wf::CLI.start(["detach", run], env: @env, cwd: @repo, out: out, err: err, clock: Wf::FakeClock.new)
    [code, out.string, err.string]
  end

  def after(run, type) = events(run).drop_while { |e| e["type"] != type }

  def test_a_terminal_runner_advertises_detach_in_its_lock
    pid, run = terminal_run("fix", "turn.started")
    assert_equal "#{pid} #{run} detach", File.read(store.run_lock_path(run)).strip
  end

  def test_a_run_waiting_on_the_owner_moves_to_the_daemon_and_ends_done_there
    start_daemon
    pid, run = terminal_run("fix", "turn.started")

    code, out, err = detach(run)
    assert_equal [0, ""], [code, err]
    assert_equal "wf: #{run} is now in the daemon (notes, fix, at approve)\n" \
                 "wf: follow it with: wf show #{run}@notes, or wf tui\n", out

    status = exit_status(pid)
    terminal = File.read(err_log)
    assert_equal 0, status.exitstatus, terminal
    assert_equal "wf: #{run} detached to the daemon; this terminal is free\n", terminal.lines.last

    detached = events(run).find { |e| e["type"] == "run.detached" } or flunk("no run.detached")
    assert_equal({ "by" => "owner", "via" => "command", "step" => "approve", "waiting" => "owner" },
                 detached["payload"])
    resumed = after(run, "run.detached")[1]
    assert_equal ["run.started", "resume"], [resumed["type"], resumed.dig("payload", "cause")]
    refute_equal pid, resumed.dig("payload", "pid")
    assert_equal [false], @held_at_spawn, "the terminal's runner had let the lock go before the child spawned"
    refute_includes types(run), "run.ended"
    assert_equal 1, types(run).count("turn.started"), "the daemon waits on the same owner turn"

    child = registry.all.find { |e| e["run"] == run } or flunk("the daemon does not hold #{run}")
    @pids << child["pid"]
    assert_equal "#{child["pid"]} #{run} detach", File.read(store.run_lock_path(run)).strip

    assert_instance_of Wf::Actions::Answer::Ok,
                       Wf::Actions::Answer.call(store: store, run: run, exit: "done", text: "ship it", key: @key)
    wait_for { state(run).state == :done }
  end

  # Requested during a script step (slice 04): wf detach says the run moves
  # when the script ends and returns at once; asking again changes nothing.
  # The script, released by the test, ends; then the run moves at the
  # boundary, before the next step is entered, and only once.
  def test_a_run_asked_during_a_script_moves_once_after_the_script_ends
    start_daemon
    pid, run = terminal_run("between", "script.started")

    line = "wf: #{run} is running a script (work: until [ -f \"$HOME/release\" ]; do sleep 0.02; done); " \
           "it moves to the daemon when the script ends\n"
    2.times { assert_equal [0, line, ""], detach(run) }
    wait_for { File.exist?(File.join(@tmp, "seen")) }
    refute_includes types(run), "run.detached", "the script is not cut off"
    File.write(File.join(@tmp, "release"), "")

    assert_equal 0, exit_status(pid).exitstatus, File.read(err_log)
    tail = after(run, "script.started").map { |e| e["type"] }
    assert_equal %w[script.started script.ended step.reported run.detached run.started], tail.first(5)
    assert_equal 1, types(run).count("run.detached")
    assert_equal 1, types(run).count("script.started"), "the script is not run again"
    detached = after(run, "run.detached")
    assert_equal({ "by" => "owner", "via" => "command", "step" => "work", "waiting" => nil }, detached[0]["payload"])
    assert_equal "resume", detached[1].dig("payload", "cause")
    @pids << registry.all.find { |e| e["run"] == run }&.fetch("pid")
    wait_for { state(run).turn_open && state(run).turn_role == "owner" }
    assert_equal 1, events(run).count { |e| e["type"] == "step.entered" && e.dig("payload", "to") == "work" }
  end

  # Cycle detach 03: the terminal's fake agent is busy in its tab (it never
  # finishes there); the daemon child's fake adapter has that same tab open,
  # its agent still at work, with queue and on_prompt played once a runner
  # there watches it.
  def agent_scripts(queue: [], on_prompt: [], status: "busy")
    @env["WF_TEST_TERMINAL_SCRIPT"] = File.join(@tmp, "terminal.yml")
    @env["WF_TEST_FAKE_SCRIPT"] = File.join(@tmp, "daemon.yml")
    File.write(@env["WF_TEST_TERMINAL_SCRIPT"], { "on_prompt" => [[{ "status" => "busy" }, { "wait" => 100_000 }]] }.to_yaml)
    @daemon_tab = { "tab" => "fake-tab-1", "pane" => "fake-pane-1", "status" => status, "queue" => queue }
    @daemon_prompts = on_prompt
  end

  def agent_env(run) = { "WF_STATE_DIR" => store.root, "WF_RUN" => run, "WF_ROLE" => "dev", "PATH" => ENV.fetch("PATH") }

  # Written once the run is known: the tab's env names it.
  def daemon_tab(run)
    File.write(@env["WF_TEST_FAKE_SCRIPT"], { "open_tabs" => [@daemon_tab.merge("env" => agent_env(run))],
                                              "on_prompt" => @daemon_prompts }.to_yaml)
  end

  def assert_adopted(run, pid)
    resumed = after(run, "run.detached")[1]
    assert_equal ["run.started", "resume"], [resumed["type"], resumed.dig("payload", "cause")]
    refute_equal pid, resumed.dig("payload", "pid")
    assert_equal [false], @held_at_spawn, "the terminal's runner had let the lock go before the child spawned"
    opened = events(run).select { |e| e["type"] == "session.opened" }.map { |e| e["payload"].values_at("tab_id", "adopted") }
    assert_equal [["fake-tab-1", false], ["fake-tab-1", true]], opened
    child = registry.all.find { |e| e["run"] == run }
    @pids << child["pid"] if child
  end

  def test_a_run_whose_agent_is_busy_moves_at_once_and_the_daemon_adopts_its_tab
    agent_scripts(queue: [{ "wait" => 3 }, { "post" => { "exit" => "done", "text" => "built" } }, { "status" => "idle" }])
    start_daemon
    pid, run = terminal_run("build", "agent.signaled")
    daemon_tab(run)

    code, out, err = detach(run)
    assert_equal [0, ""], [code, err]
    assert_equal "wf: #{run} is now in the daemon (notes, build, at build)\n", out.lines.first
    assert_equal 0, exit_status(pid).exitstatus, File.read(err_log)

    detached = events(run).find { |e| e["type"] == "run.detached" } or flunk("no run.detached")
    assert_equal({ "by" => "owner", "via" => "command", "step" => "build", "waiting" => "agent" }, detached["payload"])
    assert_adopted(run, pid)

    wait_for { state(run).state == :done }
    assert_equal 1, types(run).count("turn.started"), "the daemon watched the same turn, with no new prompt"
    ended = after(run, "run.detached").find { |e| e["type"] == "turn.ended" } or flunk("no turn.ended in the daemon")
    assert_equal [1, "reported"], ended["payload"].values_at("turn", "outcome")
  end

  def test_a_run_with_an_open_question_moves_at_once_and_the_daemon_delivers_the_answer
    agent_scripts(status: "idle", on_prompt: [[{ "post" => { "exit" => "done", "text" => "built" } }]])
    start_daemon
    pid, run = terminal_run("build", "agent.signaled")
    daemon_tab(run)
    asked = StringIO.new
    assert_equal 0, Wf::WritePath.new(env: agent_env(run), clock: Wf::Clock.new)
                                 .ask(["Which way?"], out: StringIO.new, err: asked), asked.string

    code, out, = detach(run)
    assert_equal 0, code
    assert_equal "wf: #{run} is now in the daemon (notes, build, at build)\n", out.lines.first
    assert_equal 0, exit_status(pid).exitstatus, File.read(err_log)

    detached = events(run).find { |e| e["type"] == "run.detached" } or flunk("no run.detached")
    assert_equal "question", detached.dig("payload", "waiting")
    assert_adopted(run, pid)
    assert state(run).question, "the question is still open"
    refute_includes types(run), "question.delivered"

    Wf::Actions::Reply.call(store: store, run: run, text: "Left.", key: @key)
    wait_for { state(run).state == :done }
    assert_equal 1, after(run, "run.detached").count { |e| e["type"] == "question.delivered" }
    assert_equal 1, types(run).count("turn.started")
  end
end
