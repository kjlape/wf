# frozen_string_literal: true

require "test_helper"
require "open3"
require "pty"
require "rbconfig"
require "yaml"

# Cycle detach 08: Ctrl-\ in a terminal run's own terminal moves the run to
# the daemon as wf detach does (overview Q4). The runner (the wf-terminal-run
# fixture) is in the foreground of a pty that is its controlling terminal,
# and the test types the key there, so the terminal driver signals its whole
# foreground process group: the runner and whatever it has running, as in a
# real terminal. The daemon runs in a thread under a temp XDG_STATE_HOME.
# Every process signalled is one this test spawned, and each is killed in
# teardown.
class DetachKeyTest < Minitest::Test
  include WfTestHelpers

  CHILD = File.expand_path("fixtures/wf-daemon-child", __dir__)
  TERMINAL = File.expand_path("fixtures/wf-terminal-run", __dir__)
  GIT_ENV = { "GIT_AUTHOR_NAME" => "t", "GIT_AUTHOR_EMAIL" => "t@example.invalid",
              "GIT_COMMITTER_NAME" => "t", "GIT_COMMITTER_EMAIL" => "t@example.invalid" }.freeze

  DETACH_KEY = "\x1C" # Ctrl-\
  CTRL_C = "\x03"

  WORKFLOW = <<~RUBY
    human :owner
    script :work, run: 'until [ -f "$HOME/release" ]; do sleep 0.02; done'
    script :finish, run: "true"

    workflow :fix do
      step :approve, by: :owner, prompt: "Ship it?"
      step :finish, by: :finish
    end

    workflow :between do
      step :work, by: :work
      step :approve, by: :owner, prompt: "Ship it?"
      step :finish, by: :finish
    end

    workflow :quick do
      step :finish, by: :finish
    end
  RUBY

  AGENT = <<~RUBY
    agent :dev, launch: "claude"

    workflow :build do
      step :build, by: :dev, prompt: "Build it."
    end
  RUBY

  TMUX = "mux :tmux\n#{AGENT}".freeze

  WORKTREE = <<~RUBY
    worktree
    human :owner

    workflow :fix do
      step :approve, by: :owner, prompt: "Ship it?"
    end
  RUBY

  def setup
    # A short prefix: a unix socket path is limited to 107 bytes.
    @tmp = File.realpath(Dir.mktmpdir("wfk"))
    @env = { "XDG_STATE_HOME" => File.join(@tmp, "s"), "XDG_CONFIG_HOME" => File.join(@tmp, "c"),
             "HOME" => @tmp, "PATH" => ENV.fetch("PATH"), "HERDR_BIN_PATH" => NO_HERDR, **GIT_ENV }
    @key = Wf::OwnerKey.init!(Wf::OwnerKey.dir(@env))
    @repo = File.join(@tmp, "notes")
    FileUtils.mkdir_p(@repo)
    git("init", "--quiet", "--initial-branch=main")
    workflow(WORKFLOW)
    @pids = []
    @screen = +""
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
    @reader&.kill
    [@master, @keyboard, @release].each { |io| io&.close }
    FileUtils.rm_rf(@tmp)
  end

  def git(*args)
    _, err, st = Open3.capture3(GIT_ENV, "git", "-C", @repo, *args)
    raise err unless st.success?
  end

  def workflow(source)
    File.write(File.join(@repo, "workflow.rb"), source)
    git("add", "-A")
    git("commit", "--quiet", "-m", "workflow")
    Wf::Trust.from_env(@env).trust!(Wf::Loader.digest(source))
  end

  def start_daemon
    @daemon = Wf::Daemon.new(env: @env, out: StringIO.new, signals: [], wf_argv: [RbConfig.ruby, CHILD])
    @thread = Thread.new { @daemon.run }
    wait_for { Wf::Daemon::Client.running?(@env) }
  end

  def wait_for(seconds = 20)
    deadline = Time.now + seconds
    until (got = yield)
      raise "timed out; the terminal shows:\n#{@screen}" if Time.now > deadline

      sleep 0.02
    end
    got
  end

  def registry = Wf::Daemon::Registry.new(Wf::Daemon::Paths.new(@env).held_dir)
  def store = Wf::Store.new(Wf::Project.resolve(cwd: @repo, env: @env).state_root, clock: Wf::Clock.new)
  def events(run) = store.events(run)
  def types(run) = events(run).map { |e| e["type"] }
  def state(run) = Wf::Signatures.project(events(run))
  def after(run, type) = events(run).drop_while { |e| e["type"] != type }

  # A terminal `wf run <workflow>` in the foreground of a pty of its own;
  # returns [pid, run] once the run's log has until_type.
  def terminal_run(workflow, until_type, env = {})
    before = store.runs
    @master, @keyboard, pid = PTY.spawn(@env.merge("WF_TEST_DETACH_SEEN" => File.join(@tmp, "seen"), **env),
                                        RbConfig.ruby, TERMINAL, @repo, "run", workflow, "go", unsetenv_others: true)
    @pids << pid
    @reader = Thread.new do
      loop { @screen << @master.readpartial(4096).delete("\r") }
    rescue IOError, Errno::EIO
      nil
    end
    run = nil
    wait_for do
      raise "wf run exited: #{@screen}" if Process.wait(pid, Process::WNOHANG)

      run ||= (store.runs - before).find { |r| File.exist?(store.events_path(r)) }
      run && types(run).include?(until_type)
    end
    [pid, run]
  end

  def type(key) = @keyboard.write(key)

  # The terminal's herdr, git, tmux and ps: real processes that can hang (#hang).
  def slow_herdr = { "WF_TEST_HERDR" => "1", "HERDR_BIN_PATH" => fixture("slow-herdr"), "HERDR_ENV" => "1",
                     "HERDR_WORKSPACE_ID" => "w1" }

  def slow_git
    real = ENV.fetch("PATH").split(":").map { |d| File.join(d, "git") }.find { |f| File.executable?(f) }
    File.symlink(real, File.join(@tmp, "real-git"))
    first_on_path("git" => "slow-git")
  end

  # And its tmux and ps. WF_TEST_HERDR: the workflow's own mux, not the fake.
  def slow_tmux = first_on_path("tmux" => "slow-tmux", "ps" => "slow-tmux").merge("WF_TEST_HERDR" => "1")

  def first_on_path(commands)
    bin = File.join(@tmp, "bin")
    FileUtils.mkdir_p(bin)
    commands.each { |name, file| File.symlink(fixture(file), File.join(bin, name)) }
    { "PATH" => "#{bin}:#{ENV.fetch("PATH")}" }
  end

  def fixture(name) = File.expand_path("fixtures/#{name}", __dir__)

  # The next such call hangs until #release (file: which, slow-git, slow-tmux).
  def hang(file: "hang")
    fifo = File.join(@tmp, "release")
    File.mkfifo(fifo)
    @release = File.open(fifo, File::RDWR) # no open of either end waits for the other
    File.write(File.join(@tmp, file), "")
  end

  def release = @release.syswrite("\n")

  # The key, typed while a call hangs, which goes on once the runner has it.
  def type_key_in_flight
    seen = File.join(@tmp, "seen")
    FileUtils.rm_f(seen)
    in_flight
    type DETACH_KEY
    wait_for { File.exist?(seen) }
    release
  end

  # The pid of the call that hangs, once it does.
  def in_flight
    file = File.join(@tmp, "in-flight")
    wait_for { File.exist?(file) && File.read(file).end_with?("\n") }
    File.read(file).to_i
  end

  def assert_gone(pid)
    Process.kill(0, pid)
    flunk "process #{pid} outlived the runner"
  rescue Errno::ESRCH
    pass
  end

  # Where the daemon's child finds the agent's tab: at work in it still.
  def daemon_has_the_agents_tab(tab: "fake-tab-1", pane: "fake-pane-1")
    @env["WF_TEST_FAKE_SCRIPT"] = File.join(@tmp, "daemon.yml")
    File.write(@env["WF_TEST_FAKE_SCRIPT"],
               { "open_tabs" => [{ "tab" => tab, "pane" => pane, "status" => "busy" }] }.to_yaml)
  end

  def assert_detached(pid, run, waiting)
    assert_equal 0, exit_status(pid).exitstatus, @screen
    detached = after(run, "run.detached")
    assert_equal ["key", waiting], detached.dig(0, "payload").values_at("via", "waiting")
    assert_equal ["run.started", "resume"], [detached[1]["type"], detached[1].dig("payload", "cause")]
    refute_includes types(run), "run.ended"
    @pids << registry.all.find { |e| e["run"] == run }&.fetch("pid")
  end

  def assert_interrupted(pid, run)
    assert_equal 130, exit_status(pid).exitstatus, @screen
    ended = events(run).find { |e| e["type"] == "run.ended" } or flunk("no run.ended")
    assert_equal({ "cause" => "error", "reason" => "interrupted", "rc" => 130 }, ended["payload"])
    refute_includes types(run), "run.detached"
  end

  def exit_status(pid)
    status = wait_for { Process.wait2(pid, Process::WNOHANG)&.last }
    @pids.delete(pid)
    @reader.join(5) # what it printed last is on @screen
    status
  end

  def test_ctrl_backslash_moves_a_run_waiting_on_the_owner_to_the_daemon
    start_daemon
    pid, run = terminal_run("fix", "turn.started")
    wait_for { @screen.include?("wf: #{run} started (fix); wf detach #{run} or Ctrl-\\ moves it to the daemon\n") }

    type DETACH_KEY
    assert_equal 0, exit_status(pid).exitstatus, @screen
    wait_for { @screen.include?("this terminal is free") }
    assert_includes @screen, "wf: #{run} detached to the daemon; this terminal is free\n"

    detached = after(run, "run.detached")
    assert_equal({ "by" => "owner", "via" => "key", "step" => "approve", "waiting" => "owner" },
                 detached[0]["payload"])
    assert_equal ["run.started", "resume"], [detached[1]["type"], detached[1].dig("payload", "cause")]
    @pids << registry.all.find { |e| e["run"] == run }&.fetch("pid")
    refute_includes types(run), "run.ended"
  end

  # With no daemon running, the key's refusal is wf detach's (slice 01),
  # printed in the run's terminal; the run goes on there.
  def test_with_no_daemon_the_key_says_so_and_the_run_goes_on
    pid, run = terminal_run("fix", "turn.started")

    type DETACH_KEY
    refusal = "wf: the daemon is not running; wf daemon start (or wf daemon install), then wf detach #{run}\n"
    wait_for { @screen.include?(refusal) }
    assert_nil Process.wait(pid, Process::WNOHANG), "the runner goes on"
    assert store.live?(run)
    refute_includes types(run), "run.detached"

    assert_instance_of Wf::Actions::Answer::Ok,
                       Wf::Actions::Answer.call(store: store, run: run, exit: "done", text: "ship it", key: @key)
    assert_equal 0, exit_status(pid).exitstatus, @screen
    assert_equal :done, state(run).state
  end

  # Pressed while a script runs: the terminal says what wf detach says
  # (slice 04), the script is not cut off, and the run moves after it.
  def test_the_key_during_a_script_waits_for_it_then_moves_the_run
    start_daemon
    pid, run = terminal_run("between", "script.started")

    type DETACH_KEY
    line = "wf: #{run} is running a script (work: until [ -f \"$HOME/release\" ]; do sleep 0.02; done); " \
           "it moves to the daemon when the script ends\n"
    wait_for { @screen.include?(line) }
    refute_includes types(run), "run.detached", "the script is not cut off"
    File.write(File.join(@tmp, "release"), "")

    assert_equal 0, exit_status(pid).exitstatus, @screen
    tail = after(run, "script.started").map { |e| e["type"] }
    assert_equal %w[script.started script.ended step.reported run.detached run.started], tail.first(5)
    assert_equal "key", after(run, "run.detached")[0].dig("payload", "via")
    @pids << registry.all.find { |e| e["run"] == run }&.fetch("pid")
  end

  # Ctrl-C keeps its meaning.
  def test_ctrl_c_still_ends_the_run_interrupted
    pid, run = terminal_run("fix", "turn.started")

    type CTRL_C
    assert_interrupted(pid, run)
  end

  # The terminal signals the runner's herdr, tmux and git calls with it. Neither
  # key's signal may end the run another way because one was under way.
  def test_the_key_spares_a_herdr_call_under_way
    workflow(AGENT)
    daemon_has_the_agents_tab
    start_daemon
    pid, run = terminal_run("build", "turn.started", slow_herdr)
    wait_for { events(run).any? { |e| e.dig("payload", "signal") == "busy" } }
    hang

    type_key_in_flight
    assert_detached(pid, run, "agent")
  end

  # On tmux the runner calls tmux and ps instead.
  def test_the_key_spares_a_tmux_call_under_way = assert_detached_during("hang-tmux")
  def test_the_key_spares_a_ps_call_under_way = assert_detached_during("hang-ps")

  def assert_detached_during(file)
    workflow(TMUX)
    daemon_has_the_agents_tab(tab: "@8", pane: "%10")
    start_daemon
    pid, run = tmux_run
    hang(file: file)

    type_key_in_flight
    assert_detached(pid, run, "agent")
  end

  # A terminal run on tmux, its agent prompted.
  def tmux_run
    pid, run = terminal_run("build", "turn.started", slow_tmux)
    wait_for { File.read(File.join(@tmp, "tmux-calls")).include?("paste-buffer") }
    [pid, run]
  end

  def test_the_key_spares_a_git_call_under_way
    workflow(WORKTREE)
    start_daemon
    hang
    pid, run = terminal_run("fix", "run.started", slow_git)

    type_key_in_flight
    assert_detached(pid, run, nil)
    assert_includes types(run), "worktree.created"
  end

  def test_ctrl_c_ends_the_run_and_a_herdr_call_under_way
    workflow(AGENT)
    pid, run = terminal_run("build", "turn.started", slow_herdr)
    hang
    herdr = in_flight

    type CTRL_C
    assert_interrupted(pid, run)
    assert_gone(herdr)
  end

  def test_ctrl_c_ends_the_run_and_a_tmux_call_under_way
    workflow(TMUX)
    pid, run = tmux_run
    hang(file: "hang-tmux")
    tmux = in_flight

    type CTRL_C
    assert_interrupted(pid, run)
    assert_gone(tmux)
  end

  def test_ctrl_c_ends_the_run_and_a_git_call_under_way
    workflow(WORKTREE)
    hang
    pid, run = terminal_run("fix", "run.started", slow_git)
    git = in_flight

    type CTRL_C
    assert_interrupted(pid, run)
    assert_gone(git)
  end

  # The daemon refuses the run, after the block has run.
  def refuse_once
    launch = @daemon.children.method(:launch)
    refused = false
    @daemon.children.define_singleton_method(:launch) do |*args, **opts|
      next launch.call(*args, **opts) if refused

      refused = true
      yield
      { "ok" => false, "error" => "wf: refused by the test" }
    end
  end

  def test_the_key_still_spares_a_herdr_call_once_the_run_was_taken_back
    workflow(AGENT)
    daemon_has_the_agents_tab
    start_daemon
    refuse_once {}
    pid, run = terminal_run("build", "turn.started", slow_herdr)
    wait_for { events(run).any? { |e| e.dig("payload", "signal") == "busy" } }
    type DETACH_KEY
    wait_for { @screen.include?("stays in this terminal") }
    wait_for { events(run).any? { |e| e["type"] == "session.opened" && e.dig("payload", "adopted") } }
    hang

    type_key_in_flight
    assert_equal 0, exit_status(pid).exitstatus, @screen
    assert_equal 2, types(run).count("run.detached")
    refute_includes types(run), "run.ended"
    @pids << registry.all.find { |e| e["run"] == run }&.fetch("pid")
  end

  # Ctrl-C reaches the git calls of a handover too: here one the runner
  # makes to take the run back.
  def test_ctrl_c_as_a_refused_run_is_taken_back_ends_it_interrupted
    workflow(WORKTREE)
    start_daemon
    refuse_once { hang(file: "hang-list") }
    pid, run = terminal_run("fix", "turn.started", slow_git)
    type DETACH_KEY
    git = in_flight
    3.times { type CTRL_C }

    assert_equal 130, exit_status(pid).exitstatus, @screen
    assert_gone(git)
    refute_match(/Interrupt|\.rb:\d+:in /, @screen)
    assert_includes @screen, "wf: the daemon could not take #{run} (refused by the test)\n"
    refute_includes @screen, "waiting for the daemon", "it has answered"
    assert_equal %w[run.detached run.started run.ended], types(run).last(3)
    assert_equal "interrupted", events(run).last.dig("payload", "reason")
  end

  def test_ctrl_c_during_a_handover_the_daemon_takes_changes_nothing
    start_daemon
    spawner = @daemon.children.instance_variable_get(:@spawner)
    test = self
    spawner.define_singleton_method(:spawn) do |*args, **opts|
      3.times { test.type(CTRL_C) }
      sleep 0.1
      super(*args, **opts)
    end
    pid, run = terminal_run("fix", "turn.started")
    type DETACH_KEY
    assert_detached(pid, run, "owner")
    refute_match(/Interrupt|\.rb:\d+:in /, @screen)
  end

  # Which runners trap the key: a terminal runner on a tty only. Not one
  # whose stdin is no tty, nor a daemon child (WF_DAEMON_CHILD), whose stdin
  # is /dev/null anyway. SIGQUIT's handler is put back once the run ends.
  def test_only_a_terminal_runner_on_a_tty_traps_the_key
    master, slave = PTY.open
    assert_equal [true, false, false],
                 [keys_trapped(slave), keys_trapped(StringIO.new), keys_trapped(slave, Wf::Daemon::CHILD_MARK => "1")]
  ensure
    master&.close
    slave&.close
  end

  def keys_trapped(stdin, extra_env = {})
    orig = Wf::DetachSignal.method(:signals)
    asked = []
    Wf::DetachSignal.define_singleton_method(:signals) do |key:|
      asked << key
      orig.call(key: key)
    end
    before = Signal.trap("QUIT", "SYSTEM_DEFAULT")
    Signal.trap("QUIT", before)
    clock = Wf::FakeClock.new
    err = StringIO.new
    code = Wf::CLI.start(%w[run quick x], env: @env.merge(extra_env), cwd: @repo, stdin: stdin, out: StringIO.new,
                                             err: err, clock: clock,
                                             adapter: Wf::Adapters::Fake.new({}, clock: clock, post: ->(*) { 0 }))
    assert_equal before, Signal.trap("QUIT", before), "SIGQUIT's handler is put back"
    raise "wf run did not start: #{err.string}" if asked.empty?

    asked.first
  ensure
    Wf::DetachSignal.define_singleton_method(:signals, orig)
  end
end
