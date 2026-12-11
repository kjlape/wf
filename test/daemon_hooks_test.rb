# frozen_string_literal: true

require "test_helper"

# Inbox hooks 10: while the daemon runs, a thread per hook runs a pass
# (Hooks::Pass) every 30s, backing off after a failure (P8), so the owner's
# questions go out without `wf hooks poll`. The loop is driven through the
# fake adapter (test/fixtures/wf-hook-fake) and a sleeper the test steps.
class DaemonHooksTest < Minitest::Test
  include WfTestHelpers

  FAKE = File.expand_path("fixtures/wf-hook-fake", __dir__)

  # A sleeper the test steps: each sleep is noted and waits for #go; #wake
  # (the loop's stop) lets every sleep return.
  class StepSleeper
    def initialize
      @asked = Queue.new
      @go = Queue.new
    end

    def sleep(seconds)
      @asked << seconds
      @go.pop
    end

    def wake = @go.close

    # The next delay the loop asked for, nil when none within timeout.
    def next_delay(timeout = 10) = @asked.pop(timeout: timeout)
    def go = @go << :go
  end

  def setup
    # A short prefix: a unix socket path is limited to 107 bytes.
    @tmp = File.realpath(Dir.mktmpdir("wfh"))
    @env = { "XDG_STATE_HOME" => File.join(@tmp, "s"), "XDG_CONFIG_HOME" => File.join(@tmp, "c"),
             "HOME" => @tmp, "PATH" => ENV.fetch("PATH"),
             "WF_HOOK_FAKE_LOG" => File.join(@tmp, "log.jsonl"), "WF_HOOK_FAKE_SCRIPT" => File.join(@tmp, "script.json") }
    @key = Wf::OwnerKey.init!(Wf::OwnerKey.dir(@env))
    @clock = Wf::FakeClock.new
    @out = StringIO.new
    @sleeper = StepSleeper.new
    @lookout = StepSleeper.new # the sleep between two looks for hooks added
    @stores = {}
    config(%([hooks.fake]\nadapter = "#{FAKE}"\nwhitelist = ["octocat"]\n))
  end

  def teardown
    @loop&.stop
    @daemon&.stop
    @thread&.join(5)
    FileUtils.rm_rf(@tmp)
  end

  def config(text)
    path = Wf::Config.path(@env)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, text)
  end

  def script(entries) = File.write(@env["WF_HOOK_FAKE_SCRIPT"], JSON.generate(entries))

  def store(name)
    @stores[name] ||= begin
      root = File.join(@tmp, "roots", name)
      FileUtils.mkdir_p(File.join(root, "runs"))
      Wf::Projects.new(@env).note(Struct.new(:name, :state_root, :checkout).new(name, root, File.join(@tmp, name)))
      Wf::Store.new(root, clock: @clock)
    end
  end

  def append(st, run, type, payload, author: "runner") = st.append(run, type: type, author: author, payload: payload)

  # An agent's open question in run `run` of project `name`.
  def asked(name, run)
    st = store(name)
    append(st, run, "workflow.bound", { "workflow" => "fix", "digest" => "d" })
    append(st, run, "run.started", { "cause" => "start" })
    append(st, run, "principal.bound", { "role" => "owner", "key_id" => @key.key_id, "public_key" => @key.public_key })
    append(st, run, "step.entered", { "from" => nil, "to" => "build", "trigger" => "start", "turn" => 0, "script" => false })
    append(st, run, "turn.started", { "role" => "dev", "turn" => 1 })
    append(st, run, "question.asked", { "step" => "build", "turn" => 1, "text_ref" => st.put_blob("Tabs or spaces?"),
                                        "options" => nil }, author: "agent:#{run}/dev")
  end

  # Runs the block while the run is live (its runner's lock held).
  def live(name, run, &) = store(name).hold_run(run, &)

  def logged
    path = @env["WF_HOOK_FAKE_LOG"]
    File.exist?(path) ? File.readlines(path).map { |l| JSON.parse(l) } : []
  end

  # A pass polls as well (slice 03); these are its forward calls.
  def forwards = logged.select { |r| r["verb"] == "forward" }

  def daemon_stub = Struct.new(:env, :clock).new(@env, @clock)

  def start_loop(**opts)
    @loop = Wf::Daemon::HooksLoop.new(daemon_stub, out: @out, sleeper: @sleeper, lookout: @lookout, **opts)
    @loop.start
    @loop
  end

  def elapsed
    start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    yield
    Process.clock_gettime(Process::CLOCK_MONOTONIC) - start
  end

  def lines = @out.string.lines.map(&:chomp)

  def wait_for(seconds = 15)
    deadline = Time.now + seconds
    until (got = yield)
      raise "timed out\n#{@out.string}" if Time.now > deadline

      sleep 0.02
    end
    got
  end

  def test_an_open_question_is_forwarded_and_the_next_pass_is_30s_on
    asked("alpha", "r-1")
    live("alpha", "r-1") do
      start_loop
      assert_equal 30, @sleeper.next_delay
      assert_equal ["r-1:6@alpha"], forwards.map { |r| r.dig("question", "key") }
      assert_equal ["wf: hooks: fake forwarded 1"], lines

      # An idle pass logs nothing.
      @sleeper.go
      assert_equal 30, @sleeper.next_delay
      assert_equal 1, forwards.size
      assert_equal ["wf: hooks: fake forwarded 1"], lines
    end
  end

  def test_answers_held_and_closed_are_logged_in_wf_hooks_polls_words
    asked("alpha", "r-1")
    at = "2026-12-10T10:0"
    signals = [{ "key" => "r-1:6@alpha", "kind" => "comment", "id" => "c1", "author" => "octocat", "text" => "Tabs",
                 "at" => "#{at}0:00Z", "option" => nil }]
    live("alpha", "r-1") do
      start_loop
      assert_equal 30, @sleeper.next_delay
    end
    script("poll" => { "signals" => signals })
    @sleeper.go
    assert_equal 30, @sleeper.next_delay
    assert_equal "wf: hooks: fake held 1", lines.last
    live("alpha", "r-1") do
      @sleeper.go
      assert_equal 30, @sleeper.next_delay
    end
    assert_equal ["wf: hooks: fake forwarded 1", "wf: hooks: fake held 1", "wf: hooks: fake answered 1, closed 1"], lines
  end

  def test_a_failing_adapter_backs_off_to_300s_and_a_success_returns_to_30s
    asked("alpha", "r-1")
    script("forward" => { "exit" => 3, "stderr" => "gh: not authenticated" })
    live("alpha", "r-1") do
      start_loop
      delays = [@sleeper.next_delay]
      4.times do
        @sleeper.go
        delays << @sleeper.next_delay
      end
      assert_equal [60, 120, 240, 300, 300], delays
      assert_equal "exit 3: gh: not authenticated", Wf::Hooks::State.read("fake", @env).error

      script({})
      @sleeper.go
      assert_equal 30, @sleeper.next_delay
      assert_equal [60, 120, 240, 300, 300].map { |s| "wf: hooks: fake failing: exit 3: gh: not authenticated (next try in #{s}s)" } +
                   ["wf: hooks: fake ok again", "wf: hooks: fake forwarded 1"], lines

      # Failing again starts over at 60s.
      script("forward" => { "exit" => 3 })
      asked("alpha", "r-2")
      live("alpha", "r-2") do
        @sleeper.go
        assert_equal 60, @sleeper.next_delay
      end
    end
  end

  def test_a_refused_question_keeps_30s_and_is_logged_when_the_reasons_change
    asked("alpha", "r-1")
    script("forward" => { "error" => "no repo for alpha" })
    live("alpha", "r-1") do
      start_loop
      assert_equal 30, @sleeper.next_delay
      @sleeper.go
      assert_equal 30, @sleeper.next_delay
      assert_equal ["wf: hooks: fake not forwarded: no repo for alpha"], lines

      script("forward" => { "error" => "no repo for beta" })
      @sleeper.go
      assert_equal 30, @sleeper.next_delay
      script({})
      @sleeper.go
      assert_equal 30, @sleeper.next_delay
    end
    assert_equal ["wf: hooks: fake not forwarded: no repo for alpha", "wf: hooks: fake not forwarded: no repo for beta",
                  "wf: hooks: fake forwarded 1"], lines
    assert_nil Wf::Hooks::State.read("fake", @env).error
  end

  def test_no_hooks_starts_nothing_and_no_owner_key_logs_once
    config("")
    assert_equal 0, start_loop.running
    assert_equal [], lines

    config(%([hooks.fake]\nadapter = "#{FAKE}"\nwhitelist = ["octocat"]\n))
    FileUtils.rm_rf(Wf::OwnerKey.dir(@env))
    assert_equal 0, start_loop.running
    assert_equal ["wf: hooks: no owner key; run wf owner init"], lines
  end

  def test_a_config_wf_cannot_read_is_logged_and_starts_nothing
    config("[hooks.fake]\n")
    assert_equal 0, start_loop.running
    assert_match(/\Awf: hooks: no pass until the config is fixed: .*\[hooks.fake\] has no adapter\z/, lines.join)
  end

  # -- the config, read anew for every pass --

  FAKE_HOOK = %([hooks.%s]\nadapter = "#{FAKE}"\nwhitelist = ["%s"]\n%s)
  def hook(name = "fake", whitelist: "octocat", more: "") = format(FAKE_HOOK, name, whitelist, more)

  # The hook's threads' next pass, and the delay after it.
  def next_pass
    @sleeper.go
    @sleeper.next_delay
  end

  # A look at the config for hooks added.
  def look
    @lookout.go
    assert_equal 30, @lookout.next_delay
  end

  def answer_by(author)
    { "key" => "r-1:6@alpha", "kind" => "comment", "id" => "c1", "author" => author, "text" => "Tabs",
      "at" => "2026-12-10T10:00:00Z", "option" => nil }
  end

  def test_someone_taken_off_the_whitelist_counts_no_more_from_the_next_pass
    asked("alpha", "r-1")
    live("alpha", "r-1") do
      start_loop
      assert_equal 30, @sleeper.next_delay
      config(hook(whitelist: "hubot"))
      script("poll" => { "signals" => [answer_by("octocat")] })
      assert_equal 30, next_pass
      assert_equal [["octocat", "not on the whitelist"]], Wf::Hooks::State.read("fake", @env).ignored.map { |i| i.values_at("author", "why") }
      refute(store("alpha").events("r-1").any? { |e| e["type"] == "question.answered" })

      config(hook)
      assert_equal 30, next_pass
      assert(store("alpha").events("r-1").any? { |e| e["type"] == "question.answered" })
    end
  end

  def test_what_a_hook_sends_and_its_adapters_settings_change_with_the_next_pass
    asked("alpha", "r-1")
    config(hook(more: %(sends = ["steps"]\n)))
    live("alpha", "r-1") do
      start_loop
      assert_equal 30, @sleeper.next_delay
      assert_empty forwards
      config(hook(more: %(board = "Inbox"\n)))
      assert_equal 30, next_pass
      assert_equal [{ "board" => "Inbox" }], forwards.map { |r| r.dig("hook", "settings") }
    end
  end

  def test_a_hook_taken_out_stops_and_one_added_starts
    config("")
    assert_equal 0, start_loop.running
    assert_equal 30, @lookout.next_delay

    config(hook)
    look
    assert_equal [30, 1], [@sleeper.next_delay, @loop.running]
    look
    assert_equal 1, @loop.running, "it has its thread"

    config(hook("other"))
    look
    assert_equal [30, 2], [@sleeper.next_delay, @loop.running]
    # Either's thread may be the one woken.
    wait_for do
      @sleeper.go
      @sleeper.next_delay(0.05)
      @loop.running == 1
    end

    config(hook("other") + hook)
    look
    assert_equal [30, 2], [@sleeper.next_delay, @loop.running], "and it may come back"
    assert_empty lines
  end

  # Nothing is accepted by settings wf can't read, nor by those it last read.
  def test_no_hook_passes_while_the_config_cannot_be_read
    config(hook + hook("other"))
    start_loop
    assert_equal [30, 30, 30], [@sleeper.next_delay, @sleeper.next_delay, @lookout.next_delay]
    polls = -> { [logged.size, *%w[fake other].map { |name| Wf::Hooks::State.read(name, @env).last_poll }] }
    before = polls.call
    @clock.sleep(60)
    broken = "[hooks.fake]\n"
    config(broken)
    2.times { assert_equal [30, 30], [next_pass, next_pass] }
    look
    assert_equal [before, 2], [polls.call, @loop.running]
    why = "no pass until the config is fixed: #{Wf::Config.path(@env)}:1: [hooks.fake] has no adapter"
    assert_equal ["wf: hooks: #{why}"], lines, "said once"

    config("#{hook}whitelist = [")
    assert_equal 30, next_pass
    assert_match(/no pass until the config is fixed: .*:4: not read/, lines.last)

    config(hook + hook("other"))
    3.times { assert_equal 30, next_pass }
    assert_equal "wf: hooks: the config is read again", lines.last
    assert_equal 3, lines.size
    refute_equal before, polls.call
  end

  # Made once the daemon was up: no restart needed for that either.
  def test_hooks_start_once_there_is_an_owner_key
    FileUtils.rm_rf(Wf::OwnerKey.dir(@env))
    assert_equal 0, start_loop.running
    assert_equal 30, @lookout.next_delay
    look
    assert_equal ["wf: hooks: no owner key; run wf owner init"], lines
    Wf::OwnerKey.init!(Wf::OwnerKey.dir(@env))
    look
    assert_equal [30, 1], [@sleeper.next_delay, @loop.running]
  end

  def test_stop_ends_the_look_for_hooks_too
    config("")
    start_loop
    assert_equal 30, @lookout.next_delay
    assert_operator elapsed { @loop.stop }, :<, 1
    config(hook)
    assert_equal 0, @loop.running
  end

  def test_one_thread_per_hook
    config(%([hooks.one]\nadapter = "#{FAKE}"\nwhitelist = ["octocat"]\n\n[hooks.two]\nadapter = "#{FAKE}"\nwhitelist = ["octocat"]\n))
    start_loop
    assert_equal [30, 30], [@sleeper.next_delay, @sleeper.next_delay]
    assert_equal 2, @loop.running
  end

  def test_stop_ends_sleeping_threads_at_once
    start_loop
    assert_equal 30, @sleeper.next_delay
    took = elapsed { @loop.stop }
    assert_equal 0, @loop.running
    assert_operator took, :<, 1
  end

  def test_stop_with_the_real_sleeper_ends_at_once
    @loop = Wf::Daemon::HooksLoop.new(daemon_stub, out: @out)
    @loop.start
    wait_for { File.exist?(Wf::Hooks::State.path("fake", @env)) }
    took = elapsed { @loop.stop }
    assert_equal 0, @loop.running
    assert_operator took, :<, 1
  end

  # A pass under way gets the grace to finish its call, then is let go with
  # its adapter ended: the daemon does not wait out a slow one, and none is
  # left running beside the next daemon's pass.
  def test_stop_does_not_wait_out_a_slow_adapter_call
    asked("alpha", "r-1")
    script("forward" => { "sleep" => 30 })
    live("alpha", "r-1") do
      start_loop(grace: 0.2)
      wait_for { logged.any? }
      assert_operator elapsed { @loop.stop }, :<, 3
      assert_equal 0, @loop.running
    end
  end

  # Within the grace the call finishes and what it did is kept.
  def test_stop_lets_a_call_under_way_finish
    asked("alpha", "r-1")
    script("forward" => { "sleep" => 0.3, "ref" => "example/inbox#12", "url" => "https://example.invalid/12" })
    live("alpha", "r-1") do
      start_loop
      wait_for { logged.any? }
      @loop.stop
    end
    assert_equal ["r-1:6@alpha"], Wf::Hooks::State.read("fake", @env).items.keys
  end

  # Holds the hook's lock, as a manual `wf hooks poll` does, for the block.
  # forwarding: a question's key it forwards meanwhile.
  def lock_held(forwarding: nil)
    held = Queue.new
    release = Queue.new
    manual = Thread.new do
      Wf::Hooks::State.with("fake", @env) do |state|
        held << true
        release.pop
        state.forwarded!(forwarding, root: store("alpha").root, ref: "x", url: "y", at: "z") if forwarding
      end
    end
    held.pop
    yield
  ensure
    release << true
    manual.join
  end

  def test_a_pass_waits_for_a_manual_poll_and_does_not_forward_again
    asked("alpha", "r-1")
    live("alpha", "r-1") do
      lock_held(forwarding: "r-1:6@alpha") do
        start_loop
        assert_nil @sleeper.next_delay(0.3)
      end
      assert_equal 30, @sleeper.next_delay
    end
    assert_equal [[], []], [forwards, lines]
  end

  def test_stop_does_not_wait_for_the_hooks_lock
    lock_held do
      start_loop(grace: 0.1)
      assert_nil @sleeper.next_delay(0.1)
      assert_operator elapsed { @loop.stop }, :<, 1
      assert_equal 0, @loop.running
    end
  end

  # An error that is no Hooks::Failed does not end the hook's thread.
  def test_an_unexpected_error_backs_off_too
    FileUtils.mkdir_p(Wf::Hooks::State.path("fake", @env))
    start_loop
    assert_equal 60, @sleeper.next_delay
    assert_match(/\Awf: hooks: fake failing: Is a directory.* \(next try in 60s\)\z/, lines.join)
    FileUtils.rmdir(Wf::Hooks::State.path("fake", @env))
    @sleeper.go
    assert_equal 30, @sleeper.next_delay
    assert_equal "wf: hooks: fake ok again", lines.last
  end

  # The daemon still starts when the key or the config can't be read.
  def test_an_unreadable_owner_key_is_logged_and_starts_nothing
    key = File.join(Wf::OwnerKey.dir(@env), Wf::OwnerKey::FILE)
    FileUtils.rm(key)
    FileUtils.mkdir(key)
    assert_equal 0, start_loop.running
    assert_match(/\Awf: hooks: not started: Is a directory/, lines.join)
  end

  def test_the_daemon_forwards_an_open_question_without_wf_hooks_poll
    asked("alpha", "r-1")
    live("alpha", "r-1") do
      @daemon = Wf::Daemon.new(env: @env, clock: @clock, out: @out, signals: [])
      @thread = Thread.new { @daemon.run }
      wait_for { lines.include?("wf: hooks: fake forwarded 1") }
      assert_equal ["r-1:6@alpha"], forwards.map { |r| r.dig("question", "key") }
    end
    Wf::Daemon::Client.request(@env, { "op" => "stop", "id" => "s-1", "why" => "test" })
    assert @thread.join(5), "the daemon stops"
    assert_equal 0, @daemon.hooks.running
  end
end
