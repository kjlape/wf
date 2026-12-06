# frozen_string_literal: true

require "test_helper"
require "support/acceptance"
require "rbconfig"
require "yaml"

# A machine shutting down signals every runner: systemd SIGTERMs each process
# in wf-daemon.service's cgroup (the daemon's wf run / wf resume children), and
# a terminal's runner gets SIGTERM or SIGHUP at logout. A signal mid-step is a
# crash, not the run's end: no run.ended, the run left running and unheld for
# the daemon's recovery or wf resume. Every process signalled here is one this
# test spawned.
class RunnerSignalTest < Minitest::Test
  include WfTestHelpers

  CHILD = File.expand_path("fixtures/wf-daemon-child", __dir__)

  WORKFLOW = <<~RUBY
    agent :dev, launch: "claude"

    workflow :fix do
      step :build, by: :dev, prompt: "Build it."
    end
  RUBY

  def setup
    @tmp = File.realpath(Dir.mktmpdir("wfsig"))
    @work = File.join(@tmp, "work")
    @state = File.join(@tmp, "state")
    @env = { "XDG_STATE_HOME" => File.join(@tmp, "s"), "XDG_CONFIG_HOME" => File.join(@tmp, "c"),
             "HOME" => @tmp, "PATH" => ENV.fetch("PATH"), "WF_STATE_DIR" => @state,
             "WF_TEST_FAKE_SCRIPT" => File.join(@tmp, "fake.yml"), **AcceptanceRun::GIT_ENV }
    FileUtils.mkdir_p(@work)
    File.write(File.join(@work, "workflow.rb"), WORKFLOW)
    git = ->(*args) { Open3.capture3(AcceptanceRun::GIT_ENV, "git", "-C", @work, *args).last.success? or raise }
    git.call("init", "--quiet", "--initial-branch=main")
    git.call("add", "-A")
    git.call("commit", "--quiet", "-m", "workflow")
    Wf::Trust.from_env(@env).trust!(Wf::Loader.digest(WORKFLOW))
    # The agent works on and on: the runner is mid-turn when it is signalled.
    File.write(@env["WF_TEST_FAKE_SCRIPT"], { "on_prompt" => [[{ "status" => "busy" }, { "wait" => 100_000 }]] }.to_yaml)
  end

  def teardown
    if @pid
      begin
        Process.kill("KILL", @pid)
        Process.wait(@pid)
      rescue Errno::ESRCH, Errno::ECHILD
        nil
      end
    end
    FileUtils.rm_rf(@tmp)
  end

  def store = Wf::Store.new(@state, clock: Wf::Clock.new)

  def run_id = Dir.children(File.join(@state, "runs")).first

  def events = store.events(run_id)

  def wait_for(seconds = 20)
    deadline = Time.now + seconds
    until yield
      raise "timed out" if Time.now > deadline

      sleep 0.02
    end
  end

  def signalled_mid_turn(signal)
    out = File.join(@tmp, "out.log")
    @pid = Process.spawn(@env, RbConfig.ruby, CHILD, "run", "fix", "do it", chdir: @work, out: out, err: out,
                                                                          unsetenv_others: true)
    wait_for { Dir.exist?(File.join(@state, "runs")) && run_id && events.any? { |e| e["type"] == "agent.signaled" } }
    Process.kill(signal, @pid)
    _, status = Process.wait2(@pid)
    @pid = nil
    [status, File.read(out)]
  end

  %w[TERM HUP].each do |signal|
    define_method(:"test_sig#{signal.downcase}_mid_turn_leaves_the_run_for_recovery") do
      status, out = signalled_mid_turn(signal)
      assert_equal signal, status.termsig && Signal.signame(status.termsig), out
      refute_includes events.map { |e| e["type"] }, "run.ended", out
      assert_predicate Wf::Signatures.project(events), :running?
      refute store.live?(run_id), "the run's lock is free: the run is stale"
    end
  end
end
