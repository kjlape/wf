# frozen_string_literal: true

require "test_helper"
require "open3"
require "rbconfig"

# Trust and step hooks 08: what `wf run` says and keeps when it refuses a run
# whose workflow isn't trusted.
class WaitingCliTest < Minitest::Test
  include WfTestHelpers

  CHILD = File.expand_path("fixtures/wf-daemon-child", __dir__)
  WORKFLOW = <<~RUBY
    script :prep, run: "true"
    workflow(:fix) { step :prep, by: :prep }
  RUBY

  ASKED = "wf: or approve it in github, where a request is on its way. Either way, this run then starts by itself in the background\n"
  ADDED = "wf: or approve it in github, where this run is being added to the waiting request. Either way, it then starts by itself in the background\n"
  WAITING = "wf: this run is already waiting for that; it starts by itself in the background once the workflow is trusted, here or in github\n"
  DECLINED = "wf: this run was declined in github. To run it, trust the workflow, then run it again\n"
  FULL = "wf: 10 runs are already waiting for this workflow to be trusted, so this one is not added. Run it again once it is\n"
  TOO_LONG = "wf: this run's request is too long to show in github, so it is not waiting there. Trust the workflow, then run it again\n"
  NO_DAEMON = "wf: the daemon is not running, and nothing is sent or started until it is: wf daemon start\n"

  def setup
    # A short prefix: a unix socket path is limited to 107 bytes.
    @tmp = File.realpath(Dir.mktmpdir("wfw"))
    @env = { "XDG_STATE_HOME" => File.join(@tmp, "s"), "XDG_CONFIG_HOME" => File.join(@tmp, "c"),
             "HOME" => @tmp, "PATH" => ENV.fetch("PATH"), "GIT_CONFIG_GLOBAL" => File::NULL }
    Wf::OwnerKey.init!(Wf::OwnerKey.dir(@env))
    @repo = File.join(@tmp, "notes")
    @marker = File.join(@tmp, "evaluated")
    source("File.write(#{@marker.inspect}, 'x')\n#{WORKFLOW}")
    git("init", "--quiet", "--initial-branch=main")
    hooks(github: %w[questions trust])
  end

  def teardown
    @daemon&.stop
    @thread&.join(5)
    @lock&.close
    FileUtils.rm_rf(@tmp)
  end

  def git(*args) = Open3.capture2e("git", "-C", @repo, *args).then { |out, st| st.success? || flunk(out) }

  def source(text)
    FileUtils.mkdir_p(@repo)
    File.write(File.join(@repo, "workflow.rb"), @source = text)
  end

  def digest = Wf::Loader.digest(@source)
  def today = "wf: workflow.rb is not trusted (sha256 #{digest}). Review it, then run: wf trust #{digest}\n"
  def config(text) = FileUtils.mkdir_p(File.join(@tmp, "c", "wf")) && File.write(File.join(@tmp, "c", "wf", "config.toml"), text)

  def hooks(**sends)
    config(sends.map { |name, words| %([hooks.#{name}]\nadapter = "a"\nwhitelist = ["o"]\nsends = #{words.inspect}\n) }.join)
  end

  # Something holds the daemon's lock, as a daemon that runs does.
  def daemon_up
    path = Wf::Daemon::Paths.new(@env).lock
    FileUtils.mkdir_p(File.dirname(path))
    @lock = File.open(path, File::RDWR | File::CREAT).tap { |f| f.flock(File::LOCK_EX) }
  end

  def wf(*args, env: {}, cwd: @repo)
    out = StringIO.new
    err = StringIO.new
    clock = Wf::FakeClock.new
    code = Wf::CLI.start(args, env: @env.merge(env), cwd: cwd, out: out, err: err, clock: clock,
                         adapter: Wf::Adapters::Fake.new({}, clock: clock, post: ->(*) {}))
    [code, out.string, err.string]
  end

  def refused(*args, **opts)
    code, out, err = wf("run", *args, **opts)
    assert_equal [1, ""], [code, out], err
    assert err.start_with?(today), err
    err.delete_prefix(today)
  end

  def waiting = Wf::Waiting.new(@env, clock: Wf::FakeClock.new)
  def runs = waiting.requests.flat_map { |r| r["runs"] }
  def state_files = Dir.glob(File.join(@tmp, "**", "*"), File::FNM_DOTMATCH).reject { |f| f.include?("/.git/") }.sort

  def test_without_a_trust_hook_the_refusal_is_todays_and_nothing_is_written
    none = [-> { hooks(github: %w[questions steps]) }, -> { config("") }, -> { FileUtils.rm_r(File.join(@tmp, "c")) },
            lambda {
              hooks(github: %w[trust])
              FileUtils.rm_r(Wf::OwnerKey.dir(@env))
            },
            lambda {
              FileUtils.mkdir_p(Wf::OwnerKey.dir(@env))
              File.write(File.join(Wf::OwnerKey.dir(@env), "key.pem"), "not a key")
            }]
    none.each do |set|
      set.call
      before = state_files
      [[], ["--background"]].each { |flag| assert_equal "", refused("fix", *flag, "x") }
      assert_equal before, state_files
    end
  end

  def test_a_refused_run_is_kept_and_says_so_in_the_foreground_and_the_background
    daemon_up
    assert_equal ASKED, refused("fix", "--input", "pr=42", "add", "a button")
    assert_equal WAITING, refused("fix", "--background", "--input", "pr=42", "add a button")
    request = waiting.requests.fetch(0)
    project = Wf::Project.resolve(cwd: @repo, env: @env)
    assert_equal [project.state_root, "notes", digest, nil], request.values_at("root", "project", "digest", "ended")
    assert_equal [[@repo, "fix", "add a button", { "pr" => "42" }, "main", nil, "waiting"]],
                 runs.map { |r| r.values_at("dir", "workflow", "request", "inputs", "branch", "asked_by", "state") }
    assert_equal @source, waiting.bundle(digest).bytes
    noted = Dir.glob(File.join(@tmp, "s/wf/projects/*.json")).map { |f| JSON.parse(File.read(f))["root"] }
    assert_equal [project.state_root], noted
    refute Dir.exist?(project.state_root), "no run was started"
  end

  def test_a_second_run_is_added_to_the_request
    daemon_up
    refused("fix", "x")
    assert_equal ADDED, refused("fix", "y")
  end

  def test_a_declined_run_says_so
    daemon_up
    refused("fix", "x")
    waiting.change do |requests|
      requests[0].merge!("ended" => "declined", "ended_at" => "2026-11-16T22:00:00Z")
      requests[0]["runs"][0]["state"] = "declined"
    end
    assert_equal DECLINED, refused("fix", "x")
  end

  def test_the_eleventh_run_says_so
    daemon_up
    10.times { |i| refused("fix", "run #{i}") }
    assert_equal FULL, refused("fix", "x")
  end

  LIMIT = "wf: 10 trust requests were sent for this project in the last day, so this run is not sent. " \
          "Trust the workflow, then run it again\n"

  def test_the_eleventh_request_of_a_day_says_so
    refused("fix", "x")
    waiting.change do |requests|
      requests[0]["ended"] = "declined"
      requests[0]["sends"] = ["2026-11-16T22:00:00Z"] * 10
    end
    assert_equal LIMIT, refused("fix", "--background", "y")
    assert_equal 1, runs.size
  end

  def test_a_request_too_long_says_so
    daemon_up
    assert_equal TOO_LONG, refused("fix", "x" * 20_000)
    assert_empty runs
  end

  def test_several_trust_hooks_are_all_named
    daemon_up
    hooks(github: %w[trust], fizzy: %w[trust steps], other: %w[questions])
    assert_equal ASKED.sub("github", "github or fizzy"), refused("fix", "x")
    hooks(github: %w[trust], fizzy: %w[trust], work: %w[trust])
    assert_equal WAITING.sub("github", "github, fizzy or work"), refused("fix", "x")
  end

  # Only where a line before it says the run starts by itself.
  def test_without_a_daemon_it_says_nothing_happens_until_there_is_one
    assert_equal ASKED + NO_DAEMON, refused("fix", "x")
    assert_equal ADDED + NO_DAEMON, refused("fix", "y")
    assert_equal WAITING + NO_DAEMON, refused("fix", "--background", "y")
    assert_equal TOO_LONG, refused("fix", "x" * 20_000)
  end

  def test_a_run_an_agent_asked_for_says_which
    refused("fix", "x", env: { "WF_ROLE" => "dev", "WF_RUN" => "r-77c0" })
    refused("fix", "y", env: { "WF_ROLE" => "", "WF_RUN" => "r-77c0" })
    assert_equal [{ "role" => "dev", "run" => "r-77c0" }, nil], runs.map { |r| r["asked_by"] }
  end

  def test_a_run_outside_git_or_on_no_branch_has_none
    FileUtils.rm_r(File.join(@repo, ".git"))
    refused("fix", "x")
    assert_nil runs.fetch(0)["branch"]
    git("init", "--quiet", "--initial-branch=main")
    git("commit", "--quiet", "--allow-empty", "-m", "x")
    git("checkout", "--quiet", "--detach")
    refused("fix", "y")
    assert_nil runs.last["branch"]
  end

  # What the daemon's child says is all that whoever asked gets to read.
  def test_the_daemons_child_refused_for_changed_code_waits_too
    @daemon = Wf::Daemon.new(env: @env, out: StringIO.new, signals: [], wf_argv: [RbConfig.ruby, CHILD])
    @thread = Thread.new { @daemon.run }
    sleep 0.02 until Wf::Daemon::Client.running?(@env)
    root = Wf::Project.resolve(cwd: @repo, env: @env).state_root
    answer = Wf::Daemon::Client.request(@env, { "op" => "start", "root" => root, "dir" => @repo, "workflow" => "fix",
                                                "request" => "x", "inputs" => { "pr" => "4" },
                                                "env" => @env.slice(*Wf::Daemon::ENV_KEYS) })
    assert_equal [false, today + ASKED.chomp], answer.values_at("ok", "error")
    assert_equal [[@repo, "fix", "x", { "pr" => "4" }]], runs.map { |r| r.values_at("dir", "workflow", "request", "inputs") }
    assert_equal root, waiting.requests.fetch(0)["root"]
  end

  def test_a_resume_refused_is_not_kept
    trust = Wf::Trust.from_env(@env)
    trust.trust!(digest)
    code, out, err = wf("run", "fix", "x")
    assert_equal 0, code, err
    run = Dir.children(File.join(Wf::Project.resolve(cwd: @repo, env: @env).state_root, "runs")).fetch(0)
    log = Wf::Store.new(Wf::Project.resolve(cwd: @repo, env: @env).state_root, clock: Wf::FakeClock.new).events_path(run)
    # As if its runner had died before the end.
    File.write(log, File.read(log).lines[0..-2].join)
    FileUtils.rm(File.join(trust.dir, digest))
    code, out, err = wf("resume", run)
    assert_equal [1, ""], [code, out]
    assert_match(/is not trusted/, err)
    assert_equal 1, err.lines.size, err
    refute Dir.exist?(Wf::Waiting.dir(@env))
  end

  def test_nothing_of_the_workflow_is_evaluated
    source(%(require_relative "helper"\n#{@source}))
    File.write(File.join(@repo, "helper.rb"), "File.write(#{@marker.inspect}, 'x')\n")
    _, _, err = wf("run", "fix", "x")
    assert_match(/covers workflow.rb, helper.rb/, err)
    assert_includes err, ASKED
    assert_equal %w[workflow.rb helper.rb], waiting.bundle(waiting.requests.fetch(0)["digest"]).files
    refute File.exist?(@marker)
  end

  def test_an_error_keeping_it_says_only_why_it_was_refused
    daemon_up
    FileUtils.mkdir_p(File.join(@tmp, "s", "wf"))
    File.write(Wf::Waiting.dir(@env), "in the way")
    assert_equal "", refused("fix", "x")
  end

  # It runs now, so it isn't to start by itself as well.
  def test_a_waiting_run_typed_by_hand_comes_off_the_list
    refused("fix", "--input", "a=1", "añadir")
    refused("fix", "y")
    Wf::Trust.from_env(@env).trust!(digest)
    code, _, err = wf("run", "fix", "--input", "a=1", "añadir".b)
    assert_equal 0, code, err
    assert_equal %w[withdrawn waiting], runs.map { |r| r["state"] }
    # With other inputs it's another run.
    wf("run", "fix", "--input", "a=1", "y")
    assert_equal %w[withdrawn waiting], runs.map { |r| r["state"] }
    wf("run", "fix", "y")
    assert_equal ["trusted"], waiting.requests.map { |r| r["ended"] }
  end

  def test_one_that_does_not_get_as_far_as_running_stays_on_it
    refused("nope", "x")
    refused("fix", "--background", "x")
    Wf::Trust.from_env(@env).trust!(digest)
    assert_equal [1, 1], [wf("run", "nope", "x"), wf("run", "fix", "--background", "x")].map(&:first)
    assert_equal %w[waiting waiting], runs.map { |r| r["state"] }
  end

  # Off the list once it has started, so one that fails before that is no less waiting.
  def test_one_that_fails_before_it_has_started_stays_on_it
    refused("fix", "x")
    Wf::Trust.from_env(@env).trust!(digest)
    flag = Wf::Daemon::StopFlag.new(@env)
    flag.write!(why: "kernel update")
    code, _, err = wf("run", "fix", "x")
    assert_equal [1, %w[waiting]], [code, runs.map { |r| r["state"] }], err
    flag.clear!
    assert_equal 0, wf("run", "fix", "x").first
    assert_equal %w[withdrawn], runs.map { |r| r["state"] }
  end

  # The run the daemon started because its workflow was trusted is the waiting
  # one, not one typed by hand.
  def test_the_run_that_trusting_starts_takes_nothing_off_the_list
    refused("fix", "x")
    Wf::Trust.from_env(@env).trust!(digest)
    assert_equal 0, wf("run", "fix", "x", env: { "WF_EXPECT_DIGEST" => digest }).first
    assert_equal %w[waiting], runs.map { |r| r["state"] }
  end

  # Or it might start twice.
  def test_one_that_cannot_be_taken_off_is_not_run
    refused("fix", "x")
    Wf::Trust.from_env(@env).trust!(digest)
    path = File.join(Wf::Waiting.dir(@env), "lock")
    FileUtils.rm(path)
    FileUtils.mkdir(path)
    code, _, err = wf("run", "fix", "x")
    assert_equal 1, code
    assert_match(/\Awf: Is a directory.*\n\z/, err)
    refute Dir.exist?(Wf::Project.resolve(cwd: @repo, env: @env).state_root)
    assert_equal 0, wf("run", "fix", "y").first
  end

  ALREADY = "wf: this run already started when the workflow was trusted%s. Run the same command once more to start another\n"

  # The one waiting run, as whatever trusts its workflow leaves it.
  def becomes(state, run: nil)
    Wf::Trust.from_env(@env).trust!(digest)
    waiting.change { |requests| requests[0]["runs"][0].merge!({ "state" => state, "run" => run }.compact) }
  end

  # While the block runs, r-3f2a is live, as trusting the workflow started it.
  def while_started(root: state_root, &)
    becomes("started", run: "r-3f2a")
    Wf::Store.new(root, clock: Wf::FakeClock.new).hold_run("r-3f2a", &)
  end

  def state_root = Wf::Project.resolve(cwd: @repo, env: @env).state_root
  # The runs that were started, r-3f2a apart.
  def started = Dir.glob(File.join(state_root, "runs", "*")).map { |d| File.basename(d) } - ["r-3f2a"]
  def run_started?(...) = wf("run", "fix", ...).then { |code, _, err| code.zero? || flunk(err) }

  def test_the_same_run_typed_after_trusting_started_it_is_turned_away_once
    [[], ["--background"]].each do |flag|
      refused("fix", *flag, "--input", "a=1", "add", "a button")
      while_started do
        assert_equal [1, "", format(ALREADY, ": r-3f2a")], wf("run", "fix", *flag, "--input", "a=1", "add a button")
        assert_empty started
      end
      FileUtils.rm_r([Wf::Waiting.dir(@env), Wf::Trust.from_env(@env).dir])
    end
  end

  def test_the_second_time_it_starts
    refused("fix", "x")
    while_started do
      wf("run", "fix", "x")
      2.times { run_started?("x") }
      assert_equal 2, started.size
    end
  end

  # Turned away in the background, then typed in the foreground, or the other
  # way round, is the same run.
  def test_the_second_time_it_goes_to_the_daemon_too
    refused("fix", "x")
    while_started do
      wf("run", "fix", "x")
      assert_equal [1, "", "#{Wf::CLI::DAEMON_DOWN}\n"], wf("run", "fix", "--background", "x")
    end
  end

  def test_another_projects_run_is_named_with_its_project
    refused("fix", "x")
    other = File.join(@tmp, "elsewhere")
    waiting.change { |requests| requests[0].merge!("root" => other, "project" => "acme/storefront") }
    while_started(root: other) do
      assert_equal format(ALREADY, ": r-3f2a@acme/storefront"), wf("run", "fix", "x").last
    end
  end

  def test_one_being_started_counts_as_started
    refused("fix", "x")
    becomes("starting")
    [["--background"], []].each do |flag|
      waiting.change { |requests| requests[0]["runs"][0].delete("turned_away") }
      assert_equal [1, "", format(ALREADY, "")], wf("run", "fix", *flag, "x")
    end
    run_started?("x")
    assert_equal ["starting"], runs.map { |r| r["state"] }, "whoever is starting it goes on"
  end

  def test_a_different_request_is_not_turned_away
    refused("fix", "--input", "a=1", "x")
    while_started do
      [["y"], ["x"], ["--input", "a=2", "x"], ["--input", "a=1", "X"]].each { |args| run_started?(*args) }
      other = File.join(@tmp, "copy")
      FileUtils.cp_r(@repo, other)
      assert_equal 0, wf("run", "fix", "--input", "a=1", "x", cwd: other).first
    end
  end

  def test_one_whose_run_ended_is_not_turned_away
    refused("fix", "x")
    while_started { nil }
    run_started?("x")
    becomes("failed")
    run_started?("x")
  end

  # What's checked first still comes first.
  def test_one_that_could_not_run_is_told_why_and_not_turned_away
    refused("nope", "x")
    while_started { assert_match(/no workflow :nope/, wf("run", "nope", "x").last) }
    refute runs.fetch(0).key?("turned_away")
  end

  # Trusting the workflow started that child to be the run.
  def test_the_daemons_child_is_not_turned_away
    refused("fix", "x")
    becomes("starting")
    run_started?("x", env: { "WF_DAEMON_CHILD" => "1" })
    refute runs.fetch(0).key?("turned_away")
  end

  # The daemon starts it between wf run's first look and its run.
  def test_one_the_daemon_takes_at_the_last_moment_is_turned_away
    refused("fix", "x")
    Wf::Trust.from_env(@env).trust!(digest)
    cli = Wf::CLI.new(env: @env, cwd: @repo, out: StringIO.new, err: err = StringIO.new, clock: Wf::FakeClock.new,
                      adapter: Wf::Adapters::Fake.new({}, clock: Wf::FakeClock.new, post: ->(*) {}))
    outer = self
    cli.define_singleton_method(:detach_signal) do
      outer.becomes("starting")
      super()
    end
    assert_equal 1, cli.call(%w[run fix x])
    assert_equal format(ALREADY, ""), err.string
    assert_empty started
  end

  def test_typing_a_waiting_run_by_hand_takes_it_off_the_list
    refused("fix", "x")
    Wf::Trust.from_env(@env).trust!(digest)
    @daemon = Wf::Daemon.new(env: @env, out: StringIO.new, signals: [], wf_argv: [RbConfig.ruby, CHILD])
    looking = @daemon.waiting.singleton_class
    looking.define_method(:pass) { 30 } # the daemon itself doesn't look
    @thread = Thread.new { @daemon.run }
    sleep 0.02 until Wf::Daemon::Client.running?(@env)
    code, out, err = wf("run", "fix", "--background", "x")
    assert_equal 0, code, err
    assert_match(/started in the daemon \(notes, fix\)/, out)
    assert_equal [["withdrawn"], 1], [runs.map { |r| r["state"] }, started.size]
  end
end
