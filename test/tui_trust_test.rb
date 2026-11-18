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

  def run_tui(dir, keys, before = {})
    clock = Wf::FakeClock.new
    store = Wf::Store.new(File.join(dir, ".wf"), clock: clock)
    trust = Wf::Trust.new(File.join(dir, "trust"))
    painter = Recorder.new
    Wf::Tui.run(store: store, owner_key_id: "k", input: Keys.new(clock, keys, before), painter: painter, clock: clock,
                trust: trust, workflow: File.join(dir, "workflow.rb"))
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

  def test_wf_trust_and_the_tui_share_trust_bang
    assert_equal Wf::Loader.digest("x"), Wf::Trust.digest("x")
  end
end
