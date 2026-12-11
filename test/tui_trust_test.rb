# frozen_string_literal: true

require "test_helper"
require "open3"
require "wf/tui"

# tui-v2 04: an untrusted workflow.rb shows on the top line; t reviews its
# last change in the pager, and t there trusts it.
class TuiTrustTest < Minitest::Test
  include WfTestHelpers

  NOW = Time.utc(2026, 11, 18, 12, 0, 0)
  D1 = "a" * 64
  D2 = "b" * 64
  MESSAGE = "workflow.rb not trusted; t reviews"

  def app(untrusted: D1, outdated: false)
    Wf::Tui::App.new(owner_key_id: "k", state_dir: "/s")
                .update(Wf::Tui::App::Poll.new(entries: [], now: NOW, untrusted: untrusted, outdated: outdated))
  end

  def reviewed(a, digest = D1) = a.update(Wf::Tui::App::Reviewed.new(digest: digest, text: "sha256 #{digest}\n", note: "abc1234"))
  def header(a, width: 100) = Wf::Tui::Frame.build(a, width: width, height: 6).first.rstrip

  # App

  def test_t_while_untrusted_asks_for_the_review_and_it_opens_the_trust_pager
    a = app.update("t")
    assert_equal Wf::Tui::App::Review.new(digest: D1), a.review
    p = reviewed(a)
    assert_nil p.review
    assert_equal :pager, p.mode
    assert_equal "workflow.rb  #{D1[0, 12]}", p.pager.title
    assert_equal "sha256 #{D1}\n", p.pager.text
    assert_equal Wf::Tui::App::TrustIt.new(digest: D1, note: "abc1234"), p.update("t").trust
  end

  def test_esc_closes_the_trust_pager_without_trusting
    a = reviewed(app.update("t")).update(:escape)
    assert_equal :inbox, a.mode
    assert_nil a.trust
    assert_nil a.pager
  end

  def test_t_while_trusted_does_nothing
    a = app(untrusted: nil).update("t")
    assert_nil a.review
    assert_equal :inbox, a.mode
  end

  def test_t_in_another_pager_does_nothing
    pager = Wf::Tui::App::Pager.new(title: "r-1  build", text: "x")
    assert_nil app.with(mode: :pager, pager: pager).update("t").trust
  end

  def test_trusted_shows_on_the_bottom_line_and_clears_untrusted
    a = reviewed(app.update("t")).update("t").update(Wf::Tui::App::Trusted.new(digest: D1))
    assert_equal :inbox, a.mode
    assert_nil a.trust
    assert_nil a.untrusted
    assert_equal "trusted workflow.rb (#{D1[0, 12]})", a.notice
  end

  def test_a_poll_sets_and_clears_untrusted
    assert_equal D1, app.untrusted
    assert_nil app.update(Wf::Tui::App::Poll.new(entries: [], now: NOW)).untrusted
  end

  # Frame

  def test_the_top_line_while_untrusted
    assert_equal "wf  owner k  /s  #{MESSAGE}", header(app)
  end

  def test_the_top_line_while_untrusted_and_out_of_date
    assert_equal "wf  owner k  /s  wf changed on disk; R restarts  #{MESSAGE}", header(app(outdated: true))
    narrow = header(app(outdated: true), width: 70)
    assert narrow.end_with?("wf changed on disk; R restarts  #{MESSAGE}"), narrow
  end

  def test_the_trust_pager_help_says_t_trusts
    assert_equal Wf::Tui::Frame::TRUST_HELP, Wf::Tui::Frame.build(reviewed(app.update("t")), width: 100, height: 8).last.rstrip
  end

  # The loop, with a temp repo and trust store

  def git(dir, *args)
    out, err, st = Open3.capture3({ "GIT_AUTHOR_NAME" => "t", "GIT_AUTHOR_EMAIL" => "t@example.com",
                                    "GIT_COMMITTER_NAME" => "t", "GIT_COMMITTER_EMAIL" => "t@example.com" },
                                  "git", "-C", dir, *args)
    raise err unless st.success?

    out
  end

  def repo(dir)
    git(dir, "init", "--quiet", "--initial-branch=main")
    File.write(File.join(dir, "workflow.rb"), "# v1\n")
    git(dir, "add", "-A")
    git(dir, "commit", "--quiet", "-m", "workflow v1")
    File.join(dir, "workflow.rb")
  end

  class Recorder
    attr_reader :frames

    def initialize = @frames = []
    def size = [30, 120]
    def open = nil
    def close = nil
    def paint(lines) = @frames << lines.map(&:rstrip)
  end

  # Keys one per wait, with a hook before each; each wait advances the clock.
  class Keys
    def initialize(clock, keys, before = {})
      @clock = clock
      @keys = keys
      @before = before
      @n = 0
    end

    def next_event(timeout)
      @clock.sleep(timeout)
      @before[@n]&.call
      @n += 1
      @keys.empty? ? :quit : @keys.shift
    end
  end

  def env(dir) = { "XDG_STATE_HOME" => File.join(dir, "state"), "XDG_CONFIG_HOME" => File.join(dir, "config"), "HOME" => dir }

  def run_tui(dir, keys, before = {}, **more)
    clock = Wf::FakeClock.new
    store = Wf::Store.new(File.join(dir, ".wf"), clock: clock)
    trust = Wf::Trust.from_env(env(dir))
    painter = Recorder.new
    Wf::Tui.run(store: store, owner_key_id: "k", input: Keys.new(clock, keys, before), painter: painter, clock: clock,
                trust: trust, workflow: File.join(dir, "workflow.rb"), **more)
    [painter.frames, trust]
  end

  def test_the_loop_reviews_and_trusts_with_the_commits_sha_as_the_note
    with_tmp do |dir|
      path = repo(dir)
      sha = git(dir, "log", "-1", "--format=%h").strip
      digest = Wf::Trust.digest(File.binread(path))
      frames, trust = run_tui(dir, ["t", "t", nil])
      assert_includes frames.first.first, MESSAGE
      review = frames.find { |f| f[2]&.start_with?("workflow.rb  #{digest[0, 12]}") }
      refute_nil review, "the trust pager was shown"
      assert(review.any? { |l| l.include?(digest) })
      assert(review.any? { |l| l.include?("workflow v1") })
      assert(review.any? { |l| l == "+# v1" })
      assert trust.trusted?(digest)
      assert_equal "#{sha}\n", File.read(File.join(trust.dir, digest))
      assert(frames.any? { |f| f.last == "trusted workflow.rb (#{digest[0, 12]})" })
      refute_includes frames.last.first, MESSAGE
    end
  end

  def test_a_workflow_changed_while_the_pager_was_open_is_refused_and_reread
    with_tmp do |dir|
      path = repo(dir)
      old = Wf::Trust.digest(File.binread(path))
      change = lambda do
        File.write(path, "# v2\n")
        git(dir, "commit", "--quiet", "-am", "workflow v2")
      end
      frames, trust = run_tui(dir, ["t", "t", nil], { 1 => change })
      fresh = Wf::Trust.digest(File.binread(path))
      refute trust.trusted?(old)
      refute trust.trusted?(fresh)
      after = frames.find { |f| f.last == "workflow.rb changed while you read it; t again" }
      refute_nil after
      assert_equal "workflow.rb  #{fresh[0, 12]}", after[2].split("  lines").first
      assert(after.any? { |l| l == "+# v2" })
    end
  end

  def test_a_workflow_rb_removed_while_the_pager_was_open_closes_it
    with_tmp do |dir|
      path = repo(dir)
      frames, = run_tui(dir, ["t", "t", nil], { 1 => -> { File.delete(path) } })
      gone = frames.find { |f| f.last == "workflow.rb is gone; nothing was trusted" }
      refute_nil gone
      assert_includes gone, "  nothing needs you"
    end
  end

  def test_no_workflow_rb_means_no_check
    with_tmp do |dir|
      frames, = run_tui(dir, ["t"])
      refute(frames.any? { |f| f.first.include?(MESSAGE) })
    end
  end

  # Trust and step hooks 11: the runs that waited for the workflow.

  def outcome(state, run: nil, why: nil, **more)
    Wf::Waiting::Start::Outcome.new(project: "acme/storefront", workflow: "fix", request: "a button", state: state,
                                    run: run, why: why, mine: true, **more)
  end

  # What the runs that wait become once the workflow is trusted. outcomes:
  # the list, or what makes it.
  def waiting_runs(dir, *outcomes, &block)
    Wf::Tui::WaitingRuns.new(env(dir), clock: Wf::FakeClock.new, start: block || ->(_digest) { outcomes })
  end

  # A workflow.rb in no repository.
  def workflow(dir) = File.join(dir, "workflow.rb").tap { |path| File.write(path, "# v1\n") }

  # Keeps runs refused for the workflow.rb in dir.
  def keep(dir, *requests)
    origin(dir, "acme/storefront")
    requests.each do |request|
      Wf::Waiting.new(env(dir), clock: Wf::FakeClock.new)
                 .keep(root: File.join(dir, ".wf"), project: "acme/storefront", dir: dir, workflow: "fix", request: request,
                       inputs: {}, bundle: Wf::Bundle.read(File.join(dir, "workflow.rb")))
    end
  end

  # The bottom lines of a TUI where the owner trusted the workflow and the
  # runs had time to start.
  def trusted_with(*outcomes, &block)
    with_tmp do |dir|
      workflow(dir)
      waiting = waiting_runs(dir, *outcomes, &block)
      frames, trust = run_tui(dir, ["t", "t", nil, nil], { 2 => -> { waiting.wait } }, waiting: waiting)
      assert trust.trusted?(Wf::Trust.digest("# v1\n"))
      frames.map(&:last)
    end
  end

  def test_the_review_says_how_many_runs_trusting_starts
    { %w[one] => "trusting this starts 1 waiting run", %w[one two] => "trusting this starts 2 waiting runs" }.each do |requests, said|
      with_tmp do |dir|
        workflow(dir)
        keep(dir, *requests)
        frames, = run_tui(dir, ["t", nil], waiting: waiting_runs(dir))
        review = frames.find { |f| f[2]&.start_with?("workflow.rb  ") }
        assert_includes review, said
        assert_operator review.index(said), :<, review.index { |l| l.start_with?("sha256 ") }
      end
    end
  end

  def test_the_review_with_nothing_waiting_starts_with_the_sha
    with_tmp do |dir|
      workflow(dir)
      frames, = run_tui(dir, ["t", nil], waiting: waiting_runs(dir))
      refute(frames.flatten.any? { |l| l.include?("trusting this starts") })
    end
  end

  def test_trusting_says_which_run_started
    assert_equal "trusted; started r-3f2a", trusted_with(outcome(:started, run: "r-3f2a")).last
  end

  def test_trusting_says_how_many_runs_started
    assert_equal "trusted; started 2 runs", trusted_with(outcome(:started, run: "r-1"), outcome(:started, run: "r-2")).last
  end

  def test_trusting_says_why_the_first_run_that_failed_did
    said = trusted_with(outcome(:failed, why: "no workflow\e :fxi"), outcome(:started, run: "r-1"), outcome(:outdated)).last
    assert_equal "trusted; started 1 of 3 runs: no workflow\\u{1B} :fxi", said
    assert_equal "trusted; started 1 of 2 runs: its workflow has changed since",
                 trusted_with(outcome(:started, run: "r-1"), outcome(:outdated)).last
  end

  def test_trusting_says_a_run_may_have_started
    assert_equal "trusted; started 0 of 1 runs: one may have started: the daemon did not answer",
                 trusted_with(outcome(:failed, why: "the daemon did not answer", unsure: true)).last
  end

  def test_trusting_without_a_daemon_says_the_runs_start_once_it_runs
    assert_equal "trusted; 2 runs start once the daemon runs", trusted_with(outcome(:waiting), outcome(:waiting)).last
    assert_equal "trusted; 1 run starts once the daemon runs", trusted_with(outcome(:waiting)).last
  end

  def test_trusting_with_an_older_daemon_says_the_runs_start_once_it_is_restarted
    older = outcome(:waiting, why: Wf::Waiting::Start::OLDER)
    assert_equal "trusted; 2 runs start once the daemon is restarted", trusted_with(older, older).last
  end

  def test_a_daemon_that_stops_halfway_says_the_rest_start_once_it_runs
    assert_equal "trusted; started 1 of 2 runs: 1 run starts once the daemon runs",
                 trusted_with(outcome(:started, run: "r-1"), outcome(:waiting)).last
  end

  def test_an_error_while_starting_is_a_notice
    said = trusted_with { raise Wf::Waiting::Busy, "wf: the lock is held\e by another process \xFF\nand more" }.last
    assert_equal "trusted; the lock is held\\u{1B} by another process \uFFFD", said
  end

  def test_trusting_with_nothing_waiting_says_what_it_always_did
    assert_equal "trusted workflow.rb (#{Wf::Trust.digest("# v1\n")[0, 12]})", trusted_with.last
  end

  # The real starter and a real waiting run; no daemon runs here.
  def test_trusting_goes_through_the_waiting_starter
    with_tmp do |dir|
      workflow(dir)
      keep(dir, "one")
      waiting = Wf::Tui::WaitingRuns.new(env(dir), clock: Wf::FakeClock.new)
      frames, = run_tui(dir, ["t", "t", nil, nil], { 2 => -> { waiting.wait } }, waiting: waiting)
      assert_equal "trusted; 1 run starts once the daemon runs", frames.last.last
    end
  end

  def test_runs_slow_to_start_do_not_hold_up_the_screen
    with_tmp do |dir|
      workflow(dir)
      go = Queue.new
      waiting = waiting_runs(dir) { go.pop && [outcome(:started, run: "r-3f2a")] }
      release = lambda do
        go << true
        waiting.wait
      end
      frames, = run_tui(dir, ["t", "t", "r", :escape, nil], { 4 => release }, waiting: waiting)
      said = frames.map(&:last)
      assert(frames.any? { |f| f.include?("runs") }, "the runs list opened meanwhile")
      assert_equal "trusted; started r-3f2a", said.last
      assert_operator said.index { |l| l.start_with?("trusted workflow.rb") }, :<, said.size - 1
    end
  end

  def test_the_notice_waits_until_the_bottom_line_is_free
    with_tmp do |dir|
      workflow(dir)
      go = Queue.new
      waiting = waiting_runs(dir) { go.pop && [outcome(:started, run: "r-3f2a")] }
      release = lambda do
        go << true
        waiting.wait
      end
      workflows = -> { Wf::Tui::App::Workflows.new(names: ["fix"], error: nil) }
      start = ->(*) { Wf::Tui::StartRun::Ok.new(workflow: "fix", tab: nil, run: "r-9") }
      frames, = run_tui(dir, ["t", "t", "n", nil, "x", :submit, nil, :up, nil], { 3 => release },
                        waiting: waiting, workflows: workflows, start: start)
      said = frames.map(&:last)
      assert_operator said.index("r-9 started in the daemon"), :<, said.index("trusted; started r-3f2a")
      assert_equal "trusted; started r-3f2a", said.last
    end
  end

  def test_quitting_waits_for_the_runs_being_started
    with_tmp do |dir|
      workflow(dir)
      go = Queue.new
      done = false
      waiting = waiting_runs(dir) do
        go.pop
        done = true
        []
      end
      waiting.start("x")
      clock = Wf::FakeClock.new
      File.open(File::NULL) do |nothing|
        out = StringIO.new
        # /dev/null is at its end, so the TUI quits at once.
        releaser = Thread.new do
          sleep 0.005 until out.string.include?("\e[?1049l")
          go << true
        end
        Wf::Tui.start(store: Wf::Store.new(File.join(dir, ".wf"), clock: clock), owner_key_id: "k", stdin: nothing, out: out,
                      clock: clock, waiting: waiting)
        waited = done
        releaser.join
        assert waited
      end
    end
  end

  def test_a_workflow_changed_while_reviewed_starts_nothing
    with_tmp do |dir|
      path = workflow(dir)
      keep(dir, "one")
      asked = []
      waiting = waiting_runs(dir) { |digest| asked << digest && [] }
      change = lambda do
        File.write(path, "# v2\n")
        keep(dir, "two", "three")
      end
      frames, = run_tui(dir, ["t", "t", nil], { 1 => change }, waiting: waiting)
      waiting.wait
      assert_empty asked
      after = frames.find { |f| f.last == "workflow.rb changed while you read it; t again" }
      assert_includes after, "trusting this starts 3 waiting runs", "the one that waited for the code before, too"
    end
  end

  def test_wf_trust_and_the_tui_share_trust_bang
    assert_equal Wf::Loader.digest("x"), Wf::Trust.digest("x")
  end
end
