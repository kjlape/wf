# frozen_string_literal: true

require "test_helper"
require "open3"
require "rbconfig"

# Cycle detach 10: the TUI's y on D runs `wf detach <run>` from the CLI's
# bin dir, and its first line is the notice. The terminal's runner is a
# process this test spawns (the wf-terminal-run fixture), the daemon runs in
# a thread under a temp XDG_STATE_HOME (02's harness), and `wf` in the bin
# dir is this checkout's exe/wf. Every process signalled is one this test
# spawned, and each is killed in teardown.
class TuiDetachCliTest < Minitest::Test
  include WfTestHelpers

  CHILD = File.expand_path("fixtures/wf-daemon-child", __dir__)
  TERMINAL = File.expand_path("fixtures/wf-terminal-run", __dir__)
  WF = File.expand_path("../exe/wf", __dir__)
  GIT_ENV = { "GIT_AUTHOR_NAME" => "t", "GIT_AUTHOR_EMAIL" => "t@example.invalid",
              "GIT_COMMITTER_NAME" => "t", "GIT_COMMITTER_EMAIL" => "t@example.invalid" }.freeze

  WORKFLOW = <<~RUBY
    human :owner
    script :finish, run: "true"

    workflow :fix do
      step :approve, by: :owner, prompt: "Ship it?"
      step :finish, by: :finish
    end
  RUBY

  def setup
    # A short prefix: a unix socket path is limited to 107 bytes.
    @tmp = File.realpath(Dir.mktmpdir("wfd"))
    bin = File.join(@tmp, "bin")
    FileUtils.mkdir_p(bin)
    File.write(File.join(bin, "wf"), "#!/bin/sh\nexec '#{RbConfig.ruby}' '#{WF}' \"$@\"\n")
    File.chmod(0o755, File.join(bin, "wf"))
    @env = { "XDG_STATE_HOME" => File.join(@tmp, "s"), "XDG_CONFIG_HOME" => File.join(@tmp, "c"),
             "HOME" => @tmp, "PATH" => ENV.fetch("PATH"), "HERDR_BIN_PATH" => NO_HERDR, **GIT_ENV }
    @bin_env = @env.merge("WF_BIN_DIR" => bin)
    Wf::OwnerKey.init!(Wf::OwnerKey.dir(@env))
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

  def start_daemon
    @daemon = Wf::Daemon.new(env: @env, out: StringIO.new, signals: [], wf_argv: [RbConfig.ruby, CHILD])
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
  def types(run) = store.events(run).map { |e| e["type"] }
  def err_log = File.join(@tmp, "terminal.err")

  # A terminal `wf run fix` in its own process group, waiting on the owner.
  def terminal_run
    pid = Process.spawn(@env, RbConfig.ruby, TERMINAL, @repo, "run", "fix", "go", pgroup: true, unsetenv_others: true,
                                                                                in: File::NULL, out: File::NULL, err: err_log)
    @pids << pid
    run = nil
    wait_for do
      raise "wf run exited: #{File.read(err_log)}" if Process.wait(pid, Process::WNOHANG)

      run ||= store.runs.find { |r| File.exist?(store.events_path(r)) }
      run && types(run).include?("turn.started")
    end
    [pid, run]
  end

  def tui_detach(run)
    Wf::CLI.new(env: @bin_env, cwd: @repo, out: StringIO.new, err: StringIO.new).send(:tui_detach, run)
  end

  def test_y_moves_a_terminal_run_and_the_notice_is_wf_detachs_line
    start_daemon
    pid, run = terminal_run

    assert_equal "wf: #{run} is now in the daemon (notes, fix, at approve)", tui_detach(run)

    _, status = Process.wait2(pid)
    @pids.delete(pid)
    assert_equal 0, status.exitstatus, File.read(err_log)
    detached = store.events(run).find { |e| e["type"] == "run.detached" } or flunk("no run.detached")
    assert_equal "command", detached.dig("payload", "via")
    @pids << registry.all.find { |e| e["run"] == run }&.fetch("pid")
  end

  def test_a_refusal_is_the_notice_and_the_run_stays
    _, run = terminal_run

    assert_equal "wf: the daemon is not running; wf daemon start (or wf daemon install), then wf detach #{run}",
                 tui_detach(run)
    assert store.live?(run)
    refute_includes types(run), "run.detached"
  end
end
