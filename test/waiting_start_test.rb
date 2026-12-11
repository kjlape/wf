# frozen_string_literal: true

require "test_helper"

# Trust and step hooks 09: trusting a workflow starts the runs that were
# refused because nobody had, each at most once.
class WaitingStartTest < Minitest::Test
  include WfTestHelpers

  OTHER = "#{HELLO}# another version\n".freeze

  def setup
    @tmp = File.realpath(Dir.mktmpdir("wf-test"))
    @env = { "XDG_STATE_HOME" => File.join(@tmp, "state"), "XDG_CONFIG_HOME" => File.join(@tmp, "config"),
             "HOME" => @tmp, "PATH" => ENV.fetch("PATH") }
    @clock = Wf::FakeClock.new(Time.utc(2026, 12, 11, 9, 0, 0))
    @asked = Queue.new
    @answers = Hash.new { |_, request| { "ok" => true, "run" => "r-#{request[0, 4].unpack1("H*")}" } }
    @code = Wf::Bundle.new("workflow.rb" => HELLO)
    daemon_up
  end

  def teardown
    @lock.close
    FileUtils.rm_rf(@tmp)
  end

  # Something holds the daemon's lock, as a daemon that runs does.
  def daemon_up
    path = Wf::Daemon::Paths.new(@env).lock
    FileUtils.mkdir_p(File.dirname(path))
    @lock = File.open(path, File::RDWR | File::CREAT).tap { |f| f.flock(File::LOCK_EX) }
  end

  def waiting = Wf::Waiting.new(@env, clock: @clock)
  def requests = waiting.requests
  def runs = requests.flat_map { |r| r["runs"] }
  def states = runs.to_h { |r| [r["request"], r["state"]] }
  def why = runs.to_h { |r| [r["request"], r["why"]] }
  def days(n) = @clock.sleep(n * 24 * 60 * 60)

  def checkout(name, source = HELLO)
    dir = File.join(@tmp, name)
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "workflow.rb"), source)
    dir
  end

  def keep(request, project: "acme/storefront", dir: checkout("a"), code: @code, **over)
    origin(dir, project) unless dir.include?("\0")
    waiting.keep(root: File.join(@tmp, "roots", project), project: project, dir: dir, workflow: "fix", request: request,
                 inputs: {}, bundle: code, **over)
  end

  # The daemon's end of the start op.
  def ask(request)
    @asked << request
    answer = @answers[request["request"]]
    answer.is_a?(Proc) ? answer.call(request) : answer
  end

  def start(code = @code, trust: true, **over)
    Wf::Trust.from_env(@env).trust!(code.digest) if trust
    Wf::Waiting::Start.new(@env, clock: @clock, ask: method(:ask), **over).call(code.digest)
  end

  def asked = Array.new(@asked.size) { @asked.pop }
  def said(outcomes) = outcomes.map { |o| [o.project, o.request, o.state] }

  def test_trusting_starts_every_waiting_run_of_that_code_in_every_project
    keep("one", inputs: { "pr" => "42" })
    keep("two")
    keep("three", project: "example/app", dir: checkout("b"))
    outcomes = start(run_env: { "PATH" => "/bin" })
    assert_equal [["acme/storefront", "one", :started], ["acme/storefront", "two", :started],
                  ["example/app", "three", :started]], said(outcomes)
    assert_equal({ "op" => "start_waiting", "waiting" => "#{requests[0]["id"]}/w-1", "root" => File.join(@tmp, "roots/acme/storefront"), "dir" => File.join(@tmp, "a"),
                   "workflow" => "fix", "request" => "one", "inputs" => { "pr" => "42" }, "env" => { "PATH" => "/bin" },
                   "digest" => @code.digest }, asked.first)
    assert_equal %w[started started started], states.values
    assert_equal outcomes.map(&:run), runs.map { |r| r["run"] }
    assert_equal [%w[trusted 2026-12-11T09:00:00Z]] * 2, requests.map { |r| r.values_at("ended", "ended_at") }

    assert_empty start
    assert_empty asked
  end

  def test_a_declined_or_expired_run_is_not_started
    keep("declined")
    waiting.change { |requests| requests[0]["runs"][0]["state"] = "declined" }
    keep("ended", project: "example/app")
    waiting.change { |requests| requests[1].merge!("ended" => "declined", "ended_at" => "2026-12-11T09:00:00Z") }
    keep("expired", project: "example/two")
    days 8
    assert_empty start
    assert_empty asked
  end

  # The sweep leaves a request alone while one of its runs is starting.
  def test_a_run_over_seven_days_old_is_not_started_whatever_else_its_request_holds
    keep("old")
    keep("starting")
    waiting.change { |requests| requests[0]["runs"][1]["state"] = "starting" }
    days 8
    waiting.starting do # somebody is still at it
      assert_empty start
      claimed = waiting.claim(requests[0], runs[0])
      assert_nil claimed
    end
    assert_empty asked
    # A hook sent it since, which is when its seven days began.
    waiting.change { |requests| requests[0]["sent_at"] = @clock.now.iso8601 }
    waiting.starting { assert_equal [:started], start.map(&:state) }
  end

  def test_a_run_whose_workflow_changed_is_not_started
    keep("x")
    checkout("a", OTHER)
    assert_equal [["acme/storefront", "x", :outdated]], said(start)
    assert_empty asked
    assert_equal [{ "x" => "outdated" }, "trusted"], [states, requests[0]["ended"]]
  end

  def test_a_run_whose_directory_or_workflow_is_gone_or_broken_failed
    keep("dir", dir: checkout("gone"))
    keep("file", dir: checkout("nofile"))
    keep("helper", dir: checkout("broken"))
    FileUtils.rm_r(File.join(@tmp, "gone"))
    File.delete(File.join(@tmp, "nofile", "workflow.rb"))
    checkout("broken", %(require_relative "nowhere"\n))
    assert_equal %i[failed failed failed], start.map(&:state)
    assert_empty asked
    assert_equal "#{@tmp}/gone is gone", why["dir"]
    assert_equal "no workflow for acme/storefront", why["file"]
    assert_match(/\Aworkflow.rb:1: require_relative "nowhere": /, why["helper"])
  end

  # Its directory, or what it's in, is a link to somewhere else by now.
  def test_a_run_whose_directory_is_another_projects_is_not_started
    %w[x y].each do |name|
      keep(name, dir: checkout("#{name}/src"))
      origin(checkout("elsewhere #{name}/src"), "example/app")
    end
    FileUtils.rm_r([File.join(@tmp, "x/src"), File.join(@tmp, "y")])
    File.symlink("../elsewhere x/src", File.join(@tmp, "x/src"))
    File.symlink("elsewhere y", File.join(@tmp, "y"))
    request = requests[0]
    assert_equal [nil, nil], request["runs"].map { |run| Wf::Waiting::Start.new(@env, clock: @clock).code(request, run) }
    assert_equal %i[outdated outdated], start.map(&:state)
    assert_empty asked
  end

  # So one that becomes a link between the look and the start leads nowhere else.
  def test_it_starts_where_its_directory_really_is
    keep("x")
    FileUtils.mv(File.join(@tmp, "a"), File.join(@tmp, "moved"))
    File.symlink("moved", File.join(@tmp, "a"))
    start
    assert_equal [File.join(@tmp, "moved")], asked.map { |r| r["dir"] }
  end

  def test_trusting_other_code_starts_nothing
    keep("x")
    assert_empty start(Wf::Bundle.new("workflow.rb" => OTHER))
    assert_empty start(trust: false).select { |o| o.state == :started }, "the other's trust isn't this one's"
    assert_empty asked
    assert_equal({ "x" => "waiting" }, states)
  end

  # What was kept restored from a backup, say.
  def test_a_run_its_projects_store_has_already_is_not_started_again
    keep("one")
    keep("two")
    before = File.read(File.join(Wf::Waiting.dir(@env), "requests.json"))
    ran("r-3f2a", "#{requests[0]["id"]}/w-1")
    ran("r-91be", "#{requests[0]["id"]}/w-21")
    start
    assert_equal ["two"], asked.map { |r| r["request"] }
    assert_equal({ "one" => "started", "two" => "started" }, states)
    assert_equal "r-3f2a", runs[0]["run"]
    File.write(File.join(Wf::Waiting.dir(@env), "requests.json"), before)
    FileUtils.rm_r(File.join(@tmp, "a"))
    assert_equal [["one", :started, false], ["two", :failed, true]], start.map { |o| [o.request, o.state, o.mine] },
                 "wherever its directory went"
  end

  # A run of the project's, started for a waiting one.
  def ran(run, waiting, project: "acme/storefront")
    store = Wf::Store.new(File.join(@tmp, "roots", project), clock: @clock)
    store.append(run, type: "workflow.bound", author: "runner", payload: { workflow: "fix" })
    store.append(run, type: "run.started", author: "runner", payload: { cause: "start", waiting: waiting })
  end

  # One that doesn't know to check the code, and would run what's there.
  def test_a_daemon_older_than_this_starts_nothing
    keep("x")
    @answers["x"] = ->(r) { { "ok" => false, "error" => "unknown op #{r["op"]}" } }
    outcomes = start
    assert_equal [:waiting], outcomes.map(&:state)
    assert_equal ["wf: 1 waiting run starts once the daemon is restarted, as it is an older wf (wf daemon restart)"],
                 Wf::Waiting::Start.lines(outcomes)
    @answers["x"] = { "ok" => true, "run" => "r-1" }
    assert_equal [:started], start.map(&:state)
  end

  def test_two_starters_at_once_start_a_run_once
    4.times { |i| keep("run #{i}") }
    log = File.join(@tmp, "starts")
    Wf::Trust.from_env(@env).trust!(@code.digest)
    pids = Array.new(5) do
      fork do
        ask = lambda do |request|
          File.write(log, "#{request["request"]}\n", mode: "a")
          { "ok" => true, "run" => "r-1" }
        end
        Wf::Waiting::Start.new(@env, clock: @clock, ask: ask).call(@code.digest)
        exit!(0)
      end
    end
    assert(pids.map { |pid| Process.wait2(pid).last.success? }.all?)
    assert_equal Array.new(4) { |i| "run #{i}\n" }, File.readlines(log).sort
    assert_equal %w[started] * 4, states.values
  end

  # What somebody else started meanwhile is said too, once.
  def test_a_run_another_starter_took_is_reported_as_it_ended
    keep("one")
    keep("two")
    @answers["one"] = lambda do |_|
      waiting.change { |requests| requests[0]["runs"][1].merge!("state" => "started", "run" => "r-2222") }
      { "ok" => true, "run" => "r-1111" }
    end
    assert_equal [["r-1111", true], ["r-2222", false]], start.map { |o| [o.run, o.mine] }
    assert_equal 1, asked.size
  end

  def test_a_run_left_starting_by_a_dead_process_is_not_started_again
    keep("x")
    Wf::Trust.from_env(@env).trust!(@code.digest)
    pid = fork do
      # Killed between marking the run and starting it.
      ask = ->(_) { Process.kill("KILL", Process.pid) && sleep }
      Wf::Waiting::Start.new(@env, clock: @clock, ask: ask).call(@code.digest)
    end
    assert_equal 9, Process.wait2(pid).last.termsig
    assert_equal({ "x" => "starting" }, states)

    outcomes = start
    assert_equal [["acme/storefront", "x", :failed]], said(outcomes)
    assert_equal ["wf: may have started (acme/storefront, fix \"x\"): wf stopped while it was starting"], outcomes.map(&:to_s)
    assert_equal ["wf stopped while it was starting", true], runs[0].values_at("why", "unsure")
    assert_equal "trusted", requests[0]["ended"]
    assert_empty start
    assert_empty asked
  end

  def test_a_run_that_started_though_its_starter_died_started
    %w[one two].each { |r| keep(r) }
    waiting.change { |requests| requests[0]["runs"].each { |run| run["state"] = "starting" } }
    ran("r-3f2a", "#{requests[0]["id"]}/w-1")
    assert_equal [["one", :started, "r-3f2a"], ["two", :failed, nil]], start.map { |o| [o.request, o.state, o.run] }
    assert_equal "r-3f2a", runs[0]["run"]
  end

  def test_a_run_that_started_though_the_daemon_did_not_answer_started
    keep("x")
    @answers["x"] = lambda do |r|
      ran("r-3f2a", r["waiting"])
      raise Wf::Daemon::Client::Down, "wf: the daemon did not answer"
    end
    assert_equal [[:started, "r-3f2a"]], start.map { |o| [o.state, o.run] }
  end

  def test_a_run_somebody_is_starting_is_left_to_them
    keep("x")
    @answers["x"] = lambda do |_|
      assert_empty start
      assert_equal({ "x" => "starting" }, states)
      { "ok" => true, "run" => "r-1" }
    end
    assert_equal [:started], start.map(&:state)
    assert_equal 1, asked.size
  end

  def test_one_that_fails_does_not_hold_up_the_others
    %w[refused untrusted silent raised fine].each { |r| keep(r) }
    @answers["refused"] = { "ok" => false, "refused" => true, "error" => "wf: no workflow :fxi in workflow.rb" }
    @answers["untrusted"] = { "ok" => false, "refused" => true, "error" => "wf: workflow.rb is not trusted\nwf: or approve it" }
    @answers["silent"] = ->(_) { raise Wf::Daemon::Client::Down, "wf: the daemon did not answer within 60 s" }
    @answers["raised"] = ->(_) { raise "b\xFFd" }
    assert_equal %i[failed failed failed failed started], start.map(&:state)
    assert_equal ["no workflow :fxi in workflow.rb", "workflow.rb is not trusted", "the daemon did not answer within 60 s",
                  "b�d", nil], runs.map { |r| r["why"] }
    assert_equal [nil, nil, true, true, nil], runs.map { |r| r["unsure"] }
    assert_equal 5, asked.size
    assert_empty start
  end

  def test_without_a_daemon_they_go_on_waiting
    keep("x")
    keep("changed", dir: checkout("b"))
    checkout("b", OTHER)
    @lock.close
    assert_equal [%w[x waiting], %w[changed outdated]], start.map { |o| [o.request, o.state.to_s] }
    assert_empty asked
    assert_equal({ "x" => "waiting", "changed" => "outdated" }, states)
    daemon_up
    assert_equal [:started], start.map(&:state)
  end

  def test_a_daemon_that_is_stopping_or_goes_down_leaves_them_waiting
    keep("x")
    @answers["x"] = { "ok" => false, "error" => "the daemon is stopping (kernel update)" }
    assert_equal [:waiting], start.map(&:state)
    @answers["x"] = ->(_) { raise Wf::Daemon::Client::NotRunning, "wf: the daemon is not running" }
    assert_equal [:waiting], start.map(&:state)
    # The child refuses, as a stop is asked for.
    flag = Wf::Daemon::StopFlag.new(@env)
    @answers["x"] = ->(_) { flag.write!(why: nil) && { "ok" => false, "refused" => true, "error" => "wf: wf is stopping" } }
    assert_equal [:waiting], start.map(&:state)
    assert_equal 3, asked.size
    assert_equal [:waiting], start.map(&:state)
    assert_empty asked, "nor is one asked for while it is"
    flag.clear!
    @answers["x"] = { "ok" => true, "run" => "r-1" }
    assert_equal [:started], start.map(&:state)
  end

  def test_nothing_slow_happens_under_the_lock
    keep("x")
    @answers["x"] = lambda do |_|
      Wf::Waiting.new(@env, clock: @clock, patience: 0).change { nil }
      { "ok" => true, "run" => "r-1" }
    end
    assert_equal [:started], start.map(&:state)
  end

  # One run wf can't make sense of doesn't keep the others from starting.
  def test_a_directory_that_cannot_be_is_a_failure
    keep("x", dir: "/a\0b")
    keep("y")
    assert_equal %i[failed started], start.map(&:state)
  end

  # A config wf can't read is the machine's trouble, not the runs'.
  def test_a_config_wf_cannot_read_leaves_them_waiting
    keep("x")
    FileUtils.mkdir_p(File.join(@tmp, "config", "wf"))
    File.write(Wf::Config.path(@env), "nonsense\n")
    assert_raises(Wf::Config::Error) { start }
    assert_equal({ "x" => "waiting" }, states)
  end

  def test_nothing_waiting_writes_nothing
    Wf::Trust.from_env(@env).trust!(@code.digest)
    assert_empty start
    refute Dir.exist?(Wf::Waiting.dir(@env))
  end

  # What an agent typed is said to the owner, on one line of their terminal.
  def test_what_is_said_of_a_run_is_one_line_and_moves_no_cursor
    keep("clear\e[2J\nwf: r-1 started‮#{"x" * 300}", project: "acme/storefront")
    checkout("a", OTHER)
    line = start.fetch(0).to_s
    shown = "clear\\u{1B}[2J wf: r-1 started\\u{202E}".then { |t| "#{t}#{"x" * (200 - t.length)}…" }
    assert_equal %(wf: not started (acme/storefront, fix "#{shown}"): its workflow has changed since), line
  end
end
