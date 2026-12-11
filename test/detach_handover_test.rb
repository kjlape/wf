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
  def start_daemon(wf_argv: [RbConfig.ruby, CHILD])
    @daemon = Wf::Daemon.new(env: @env, out: StringIO.new, signals: [], wf_argv: wf_argv)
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
    pid = spawn_terminal("run", workflow, "go", err: err_log)
    run = nil
    wait_for do
      raise "wf run exited: #{File.read(err_log)}" if Process.wait(pid, Process::WNOHANG)

      run ||= (store.runs - before).find { |r| File.exist?(store.events_path(r)) }
      run && types(run).include?(until_type)
    end
    [pid, run]
  end

  def spawn_terminal(*args, err:)
    pid = Process.spawn(@env.merge("WF_TEST_DETACH_SEEN" => File.join(@tmp, "seen")), RbConfig.ruby, TERMINAL,
                        @repo, *args, pgroup: true, unsetenv_others: true, in: File::NULL,
                                      out: File::NULL, err: err)
    @pids << pid
    pid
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
    assert_equal %w[terminal daemon], events(run).select { |e| e["type"] == "run.started" }.map { |e| e.dig("payload", "holder") }
    assert_equal [false], @held_at_spawn, "the terminal's runner had let the lock go before the child spawned"
    refute_includes types(run), "run.ended"
    assert_equal 1, types(run).count("turn.started"), "the daemon waits on the same owner turn"

    child = registry.all.find { |e| e["run"] == run } or flunk("the daemon does not hold #{run}")
    @pids << child["pid"]
    assert_equal "#{child["pid"]} #{run}", File.read(store.run_lock_path(run)).strip, "the daemon's child can't be detached"
    assert_equal [1, "", "wf: #{run} is already in the daemon\n"], detach(run)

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

  # A daemon from before WF_DAEMON_CHILD, still running after wf was upgraded
  # under it, spawns this wf without the mark.
  def test_a_run_moves_to_a_daemon_of_an_older_wf
    start_daemon(wf_argv: ["env", "-u", Wf::Daemon::CHILD_MARK, RbConfig.ruby, CHILD])
    pid, run = terminal_run("fix", "turn.started")

    code, out, err = detach(run)
    assert_equal [0, "wf: #{run} is now in the daemon (notes, fix, at approve)\n", ""], [code, out.lines.first, err]
    assert_equal 0, exit_status(pid).exitstatus, File.read(err_log)
    assert_equal "daemon", events(run).reverse.find { |e| e["type"] == "run.started" }.dig("payload", "holder")
    child = registry.all.find { |e| e["run"] == run }&.fetch("pid") or flunk("the daemon does not hold #{run}")
    @pids << child
    assert_equal "#{child} #{run}", File.read(store.run_lock_path(run)).strip, "the daemon's child can't be detached"
    header = Wf::Views::Run.header_lines(Wf::Views::Run.build(store, run: run, now: Time.now).header)
    assert_equal 1, header.count { |l| l.start_with?("detached:") }, header.join("\n")
    assert_equal 0, header.grep(/resumed/).size, header.join("\n")
  end

  # What a run of that daemon's starts is a terminal's: its parent is the
  # run's, not the daemon.
  def test_a_wf_run_started_in_a_run_of_an_older_wfs_daemon_is_a_terminals
    nested = "exec #{RbConfig.ruby} #{TERMINAL} #{@repo} run quick y"
    source = "#{WORKFLOW}\nscript :nest, run: #{nested.inspect}\n" \
             "workflow(:outer) { step :nest, by: :nest }\nworkflow(:quick) { step :finish, by: :finish }\n"
    File.write(File.join(@repo, "workflow.rb"), source)
    Wf::Trust.from_env(@env).trust!(Wf::Loader.digest(source))
    start_daemon(wf_argv: ["env", "-u", Wf::Daemon::CHILD_MARK, RbConfig.ruby, CHILD])
    code = Wf::CLI.start(%w[run outer --background x], env: @env, cwd: @repo, out: StringIO.new, err: (err = StringIO.new))
    assert_equal 0, code, err.string

    wait_for { store.runs.size == 2 && store.runs.all? { |r| state(r).state == :done } }
    holders = store.runs.to_h do |r|
      [events(r).find { |e| e["type"] == "workflow.bound" }.dig("payload", "workflow"),
       events(r).find { |e| e["type"] == "run.started" }.dig("payload", "holder")]
    end
    assert_equal({ "outer" => "daemon", "quick" => "terminal" }, holders)
  end

  def answer(run) = Wf::Actions::Answer.call(store: store, run: run, exit: "done", text: "ship it", key: @key)

  def started_pids(run) = events(run).select { |e| e["type"] == "run.started" }.map { |e| e.dig("payload", "pid") }

  # Slice 06: the daemon's child refuses (here it exits at once), so the
  # terminal's runner takes the run back and carries it on to done.
  def test_a_run_the_daemon_cannot_take_stays_in_its_terminal
    start_daemon(wf_argv: [RbConfig.ruby, "-e", "exit 1"])
    pid, run = terminal_run("fix", "turn.started")

    code, out, err = detach(run)
    line = "wf: the daemon could not take #{run} (the run's process exited before it started); " \
           "#{run} stays in this terminal\n"
    assert_equal [1, "", line], [code, out, err]
    wait_for { File.read(err_log).include?("stays in this terminal") }
    assert_includes File.read(err_log), line
    assert store.live?(run), "the terminal's runner holds the run again"
    assert_equal "#{pid} #{run} detach", File.read(store.run_lock_path(run)).strip
    assert_equal [pid, pid], started_pids(run), "no run.started from the daemon"
    assert_equal 1, types(run).count("turn.started"), "the same owner turn is waited on"

    assert_instance_of Wf::Actions::Answer::Ok, answer(run)
    assert_equal 0, exit_status(pid).exitstatus, File.read(err_log)
    assert_equal :done, state(run).state
  end

  # A refused handover clears the request: a later signal starts a new
  # attempt, which the daemon may take.
  def test_a_later_detach_after_a_refusal_tries_again
    start_daemon(wf_argv: [RbConfig.ruby, "-e", "exit 1"])
    pid, run = terminal_run("fix", "turn.started")
    assert_equal 1, detach(run)[0]
    wait_for { store.live?(run) && started_pids(run).size == 2 }

    @daemon.children.instance_variable_get(:@spawner).instance_variable_set(:@wf_argv, [RbConfig.ruby, CHILD])
    code, out, = detach(run)
    assert_equal 0, code
    assert_equal "wf: #{run} is now in the daemon (notes, fix, at approve)\n", out.lines.first
    assert_equal 0, exit_status(pid).exitstatus, File.read(err_log)
    assert_equal 2, types(run).count("run.detached")
  end

  # The daemon refuses the run, after the block has had its way with what a
  # wf resume would need.
  def refuse_once
    @daemon.children.define_singleton_method(:launch) do |entry, *, **|
      yield entry["run"]
      { "ok" => false, "error" => "wf: refused by the test" }
    end
  end

  # The runner was driving the run a moment ago: what wf resume would refuse
  # over (here a digest no longer trusted, the owner's key gone, the
  # checkout's git broken) does not cost it the run.
  def test_the_runner_takes_the_run_back_when_wf_resume_would_not
    workflow = "worktree\n#{WORKFLOW}"
    File.write(File.join(@repo, "workflow.rb"), workflow)
    git("commit", "-qam", "worktree")
    trust = Wf::Trust.from_env(@env)
    key_dir = Wf::OwnerKey.dir(@env)
    breakages = {
      "untrusted" => -> { FileUtils.rm_f(File.join(trust.dir, Wf::Loader.digest(workflow))) },
      "no owner key" => -> { FileUtils.mv(key_dir, "#{key_dir}.off") },
      "no repository" => -> { FileUtils.mv(File.join(@repo, ".git"), File.join(@repo, "git.off")) }
    }
    start_daemon
    breakages.each do |name, break_it|
      trust.trust!(Wf::Loader.digest(workflow))
      refuse_once { break_it.call }
      pid, run = terminal_run("fix", "turn.started")
      code, _, err = detach(run)
      assert_equal [1, "wf: the daemon could not take #{run} (refused by the test); #{run} stays in this terminal\n"],
                   [code, err], "#{name}: #{File.read(err_log)}"
      FileUtils.mv(File.join(@repo, "git.off"), File.join(@repo, ".git")) if name == "no repository"
      FileUtils.mv("#{key_dir}.off", key_dir) if name == "no owner key"
      assert store.live?(run), name
      assert_instance_of Wf::Actions::Answer::Ok, answer(run), name
      assert_equal 0, exit_status(pid).exitstatus, "#{name}: #{File.read(err_log)}"
      assert_equal :done, state(run).state, name
    end
  end

  # wf clean --force, say, ended it meanwhile: nothing is left to keep.
  def test_a_run_that_ended_during_the_handover_is_not_taken_back
    start_daemon
    refuse_once do |run|
      store.append(run, type: "run.ended", author: "runner", payload: { "cause" => "error", "reason" => "abandoned", "rc" => 1 })
    end
    pid, run = terminal_run("fix", "turn.started")
    assert_equal [1, "", "wf: #{run} has ended\n"], detach(run)
    assert_equal 1, exit_status(pid).exitstatus
    assert_match(/run #{run} ended/, File.read(err_log).lines.last)
    refute_includes File.read(err_log), "stays in this terminal"
    assert_equal "run.ended", types(run).last
  end

  # The run can't be kept (its log can't be written): no traceback, and the
  # terminal says nobody holds it.
  def test_a_run_that_cannot_be_kept_says_nobody_holds_it
    skip "root writes any file" if Process.uid.zero?

    start_daemon
    log = nil
    refuse_once { |run| File.chmod(0o400, log = store.events_path(run)) }
    pid, run = terminal_run("fix", "turn.started")
    Process.kill("USR1", pid)
    assert_equal 1, exit_status(pid).exitstatus
    terminal = File.read(err_log)
    assert_equal "wf: #{run}'s runner could not hand it to the daemon; wf resume #{run} --background\n", terminal.lines.last
    refute_match(/\.rb:\d+:in /, terminal)
    refute_includes terminal, "stays in this terminal"
    refute store.live?(run)
  ensure
    File.chmod(0o600, log) if log && File.exist?(log)
  end

  # Ctrl-C while the run is handed over: the handover is finished first.
  # Pressed more than once here, as an impatient owner does.
  def ctrl_c(pid, times: 3)
    times.times do
      Process.kill("INT", pid)
      sleep 0.03
    end
  end

  # Presses Ctrl-C every few ms, from now until pid exits; its exit status.
  def mash_ctrl_c(pid)
    loop do
      _, status = Process.wait2(pid, Process::WNOHANG)
      if status
        @pids.delete(pid)
        return status
      end
      Process.kill("INT", pid)
      sleep 0.002
    end
  end

  def waiting_line(run) = "wf: waiting for the daemon to answer about #{run}; then #{run} ends or stays in the daemon\n"
  def detached_line(run) = "wf: #{run} detached to the daemon; this terminal is free\n"

  # The terminal took the run back and ended it as Ctrl-C does.
  def assert_interrupted(pid, run, why, status = exit_status(pid))
    terminal = File.read(err_log)
    assert_equal 130, status.exitstatus, terminal
    refute_match(/Interrupt|\.rb:\d+:in /, terminal)
    assert_equal [waiting_line(run), "wf: the daemon could not take #{run} (#{why})\n",
                  "wf: run #{run} ended error (interrupted)\n"], terminal.lines.last(3)
    assert_equal 1, terminal.scan(waiting_line(run)).size
    assert_equal %w[run.detached run.started run.ended], types(run).last(3)
    assert_equal({ "cause" => "error", "reason" => "interrupted", "rc" => 130 }, events(run).last["payload"])
    assert_equal [pid, pid], started_pids(run)
    refute store.live?(run)
  end

  def test_ctrl_c_during_a_handover_the_daemon_takes_leaves_the_run_in_the_daemon
    start_daemon
    pid = nil
    test = self
    spawner = @daemon.children.instance_variable_get(:@spawner)
    spawner.define_singleton_method(:spawn) do |argv, **opts|
      test.ctrl_c(pid)
      super(argv, **opts)
    end
    pid, run = terminal_run("fix", "turn.started")
    assert_equal 0, detach(run)[0]

    assert_equal 0, exit_status(pid).exitstatus, File.read(err_log)
    assert_equal [waiting_line(run), detached_line(run)], File.readlines(err_log).last(2)
    assert_equal 1, File.read(err_log).scan(waiting_line(run)).size
    refute_match(/Interrupt|\.rb:\d+:in /, File.read(err_log))
    refute_includes types(run), "run.ended"
    assert store.live?(run)
    @pids << registry.all.find { |e| e["run"] == run }&.fetch("pid")
  end

  def test_ctrl_c_during_a_handover_the_daemon_refuses_ends_the_run_interrupted
    start_daemon
    pid = nil
    refuse_once { ctrl_c(pid) }
    pid, run = terminal_run("fix", "turn.started")
    Process.kill("USR1", pid)
    assert_interrupted(pid, run, "refused by the test")
  end

  # Another process than the daemon answers its socket, or never does.
  def socket_server(&block)
    path = Wf::Daemon::Paths.new(@env).socket
    FileUtils.mkdir_p(File.dirname(path))
    server = UNIXServer.new(path)
    thread = Thread.new do
      conn = server.accept
      conn.gets
      block.call(conn)
    end
    [server, thread]
  end

  def test_ctrl_c_during_a_handover_the_daemon_dies_in_ends_the_run_interrupted
    pid = nil
    server, thread = socket_server do |conn|
      ctrl_c(pid)
      conn.close
    end
    pid, run = terminal_run("fix", "turn.started")
    Process.kill("USR1", pid)
    assert_interrupted(pid, run, "the daemon closed the connection without an answer")
  ensure
    thread&.kill
    server&.close
  end

  def test_ctrl_c_during_a_handover_the_daemon_never_answers_ends_the_run_interrupted
    @env["WF_TEST_HANDOVER_WAIT"] = "0.5"
    pid = nil
    server, thread = socket_server do |_conn|
      ctrl_c(pid)
      sleep
    end
    pid, run = terminal_run("fix", "turn.started")
    Process.kill("USR1", pid)
    assert_interrupted(pid, run, "the daemon did not answer within 0.5 s")
  ensure
    thread&.kill
    server&.close
  end

  # The first Ctrl-C is answered at once, while the daemon has yet to.
  def test_the_first_ctrl_c_during_a_handover_says_what_it_waits_for
    server, thread = socket_server { |conn| conn.puts('{"ok":false,"error":"wf: no"}') if sleep }
    pid, run = terminal_run("fix", "turn.started")
    Process.kill("USR1", pid)
    wait_for { types(run).include?("run.detached") }
    refute_includes File.read(err_log), "waiting for the daemon"
    Process.kill("INT", pid)
    wait_for { File.read(err_log).include?(waiting_line(run)) }
    assert_nil Process.wait(pid, Process::WNOHANG), "the handover is still under way"
    Process.kill("INT", pid)
    sleep 0.1
    thread.wakeup
    assert_interrupted(pid, run, "no")
  ensure
    thread&.kill
    server&.close
  end

  # Ctrl-C held down from the handover until the terminal is free.
  def test_ctrl_c_held_down_through_a_refused_handover_ends_the_run_once
    start_daemon
    refuse_once { sleep 0.2 }
    pid, run = terminal_run("fix", "turn.started")
    Process.kill("USR1", pid)
    wait_for { types(run).include?("run.detached") }
    status = mash_ctrl_c(pid)
    assert_interrupted(pid, run, "refused by the test", status)
  end

  def test_ctrl_c_held_down_through_a_handover_the_daemon_takes
    start_daemon
    pid, run = terminal_run("fix", "turn.started")
    Process.kill("USR1", pid)
    wait_for { types(run).include?("run.detached") }
    status = mash_ctrl_c(pid)
    terminal = File.read(err_log)
    assert_equal 0, status.exitstatus, terminal
    assert_equal [waiting_line(run), detached_line(run)], terminal.lines.last(2)
    assert_equal 1, terminal.scan(waiting_line(run)).size
    refute_includes types(run), "run.ended"
    @pids << registry.all.find { |e| e["run"] == run }&.fetch("pid")
  end

  # The interrupted run's cleanup runs, as after any Ctrl-C, and can be
  # interrupted itself.
  def test_ctrl_c_after_a_refused_handover_still_interrupts_the_cleanup
    workflow = "script :tidy, run: \"sleep 1\"\ncleanup :tidy\n#{WORKFLOW}"
    File.write(File.join(@repo, "workflow.rb"), workflow)
    Wf::Trust.from_env(@env).trust!(Wf::Loader.digest(workflow))
    start_daemon
    pid = nil
    refuse_once { ctrl_c(pid) }
    pid, run = terminal_run("fix", "turn.started")
    Process.kill("USR1", pid)
    wait_for { types(run).include?("cleanup.started") }
    Process.kill("INT", pid)
    assert_equal 130, exit_status(pid).exitstatus, File.read(err_log)
    assert_equal "interrupted", events(run).find { |e| e["type"] == "cleanup.ended" }.dig("payload", "error")
    assert_equal "interrupted", events(run).last.dig("payload", "reason")
  end

  # Another runner (a TUI's wf resume, say) takes the lock in the handover's
  # window: the terminal's runner and wf detach say so, and neither claims
  # the daemon has it; the other carries the run on.
  def test_a_run_taken_by_another_runner_meanwhile_is_left_to_it
    start_daemon
    other_err = File.join(@tmp, "other.err")
    other = nil
    test = self
    @daemon.children.define_singleton_method(:launch) do |entry, _argv, **|
      other = test.spawn_terminal("resume", entry["run"], err: other_err)
      test.wait_for { test.store.live?(entry["run"]) }
      { "ok" => false, "error" => "wf: refused by the test" }
    end
    pid, run = terminal_run("fix", "turn.started")

    code, out, err = detach(run)
    assert_equal [0, "wf: #{run} is now held by another runner\n", ""], [code, out, err]
    assert_equal 0, exit_status(pid).exitstatus, File.read(err_log)
    assert_equal "wf: #{run} is now held by another runner\n", File.read(err_log).lines.last
    assert_equal "#{other} #{run} detach", File.read(store.run_lock_path(run)).strip
    refute_includes started_pids(run).drop(1), pid

    assert_instance_of Wf::Actions::Answer::Ok, answer(run)
    assert_equal 0, exit_status(other).exitstatus, File.read(other_err)
    assert_equal :done, state(run).state
  end

  # The same, with the daemon's own child spawned too: the other runner's
  # run.started is not the child's, so nobody says the run is in the daemon.
  def test_a_run_another_runner_takes_before_the_daemons_child_is_not_said_to_have_moved
    start_daemon
    other_err = File.join(@tmp, "other.err")
    other = nil
    test = self
    spawner = @daemon.children.instance_variable_get(:@spawner)
    spawner.define_singleton_method(:spawn) do |argv, **opts|
      unless other
        other = test.spawn_terminal("resume", argv[1], err: other_err)
        test.wait_for { test.store.live?(argv[1]) }
      end
      super(argv, **opts)
    end
    pid, run = terminal_run("fix", "turn.started")

    code, out, err = detach(run)
    assert_equal [0, "wf: #{run} is now held by another runner\n", ""], [code, out, err]
    assert_equal 0, exit_status(pid).exitstatus, File.read(err_log)
    assert_equal "wf: #{run} is now held by another runner\n", File.read(err_log).lines.last
    refute_includes File.read(err_log), "detached to the daemon"
    refute_includes File.read(err_log), "stays in this terminal"
    assert_equal "terminal", events(run).reverse.find { |e| e["type"] == "run.started" }.dig("payload", "holder")
    refute(Wf::Views::Run.header_lines(Wf::Views::Run.build(store, run: run, now: Time.now).header)
                         .any? { |l| l.start_with?("detached") })

    assert_instance_of Wf::Actions::Answer::Ok, answer(run)
    assert_equal 0, exit_status(other).exitstatus, File.read(other_err)
  end

  # A stray SIGUSR1 does nothing to a daemon child: its default action would
  # kill it.
  def test_a_daemon_child_sent_the_detach_signal_goes_on
    start_daemon
    _, run = terminal_run("fix", "turn.started")
    assert_equal 0, detach(run)[0]
    child = registry.all.find { |e| e["run"] == run }&.fetch("pid") or flunk("the daemon does not hold #{run}")
    @pids << child
    before = events(run)

    Process.kill("USR1", child)
    sleep 0.3
    assert_equal before, events(run)
    assert_equal "#{child} #{run}", File.read(store.run_lock_path(run)).strip
    assert_equal child, registry.all.find { |e| e["run"] == run }&.fetch("pid")

    assert_instance_of Wf::Actions::Answer::Ok, answer(run)
    wait_for { state(run).state == :done }
  end

  # A stop requested during the handover: the daemon refuses, the runner
  # still takes the run back (never left unheld), and the stop then pauses
  # it at once, as it pauses every terminal run.
  def test_a_run_refused_by_a_stopping_daemon_is_taken_back_and_paused
    start_daemon
    env = @env
    @daemon.children.define_singleton_method(:launch) do |*, **|
      Wf::Daemon::StopFlag.new(env).write!(why: "test")
      { "ok" => false, "error" => "wf: the daemon is stopping" }
    end
    pid, run = terminal_run("fix", "turn.started")

    Process.kill("USR1", pid)
    assert_equal Wf::Runner::PAUSED_RC, exit_status(pid).exitstatus, File.read(err_log)
    assert_includes File.read(err_log), "wf: the daemon could not take #{run} (the daemon is stopping); " \
                                        "#{run} stays in this terminal\n"
    assert_equal %w[run.detached run.started run.paused], types(run).last(3)
    assert_equal [pid, pid], started_pids(run)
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
    opened = events(run).select { |e| e["type"] == "session.opened" }.map { |e| e["payload"].values_at("window_id", "adopted") }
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

  # With inbox hooks: a question that went out before the move, answered on
  # the service while nobody holds the run. The pass holds the answer, its
  # item stays open, and a pass after the move records it, with via, and closes it.
  def test_a_hooks_answer_during_a_handover_reaches_the_agent_in_the_daemon
    agent_scripts(status: "idle", on_prompt: [[{ "post" => { "exit" => "done", "text" => "built" } }]])
    start_daemon
    _, run = terminal_run("build", "agent.signaled")
    daemon_tab(run)
    assert_equal 0, Wf::WritePath.new(env: agent_env(run), clock: Wf::Clock.new)
                                 .ask(["Which way?"], out: StringIO.new, err: StringIO.new)
    assert_equal 1, hook_pass.fetch("forwarded")

    gap = nil
    @daemon.children.define_singleton_method(:launch) do |*args, **opts|
      gap = @in_gap.call
      super(*args, **opts)
    end
    @daemon.children.instance_variable_set(:@in_gap, -> { [store.live?(run), hook_pass("Left.")] })
    assert_equal 0, detach(run)[0]
    assert_equal [false, { "forwarded" => 0, "answered" => 0, "held" => 1, "closed" => 0 }], gap
    child = registry.all.find { |e| e["run"] == run }
    @pids << child["pid"] if child
    assert_equal 0, types(run).count("question.answered")

    assert_equal({ "forwarded" => 0, "answered" => 1, "held" => 0, "closed" => 1 }, hook_pass("Left."))
    wait_for { state(run).state == :done }
    answered = after(run, "run.detached").find { |e| e["type"] == "question.answered" } or flunk("not answered")
    assert_equal %w[fake octocat], answered.dig("payload", "via").values_at("hook", "author")
    assert_equal 1, types(run).count("question.delivered")
    assert_equal 1, types(run).count("turn.started")
    assert_empty Wf::Hooks::State.read("fake", @env).ignored
  end

  # One pass of a hook whose adapter is a stand-in: the whitelisted octocat
  # has commented text on every item. Returns what the pass did.
  def hook_pass(text = nil)
    hook = Wf::Hooks::Hook.new(name: "fake", adapter: "fake", whitelist: ["octocat"], settings: {})
    call = lambda do |_, verb, body, **|
      next { "ref" => "1", "url" => "https://example.invalid/1" } if verb == "forward"
      next {} if verb == "close"

      signals = body[:items].map do |item|
        { "key" => item[:key], "kind" => "comment", "id" => "c1", "author" => "octocat", "text" => text,
          "at" => "2026-12-10T10:00:00Z", "option" => nil }
      end
      { "signals" => text ? signals : [] }
    end
    Wf::Hooks::Pass.new(hook, env: @env, clock: Wf::Clock.new, key: @key, call: call).run.counts
  end
end
