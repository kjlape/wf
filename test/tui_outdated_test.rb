# frozen_string_literal: true

require "test_helper"
require "wf/tui"

# tui-v2 01: a TUI running older code than the code on disk says so, and R
# restarts it in place.
class TuiOutdatedTest < Minitest::Test
  include WfTestHelpers

  NOW = Time.utc(2026, 11, 18, 12, 0, 0)
  MESSAGE = "wf changed on disk; R restarts"

  def app = Wf::Tui::App.new(owner_key_id: "abc123", state_dir: "/home/me/.wf")
  def poll(outdated: false, live: 0) = Wf::Tui::App::Poll.new(entries: [], now: NOW, live: live, outdated: outdated)
  def header(a, width) = Wf::Tui::Frame.build(a, width: width, height: 6).first

  # App

  def test_r_does_nothing_before_outdated
    a = app.update(poll).update("R")
    refute a.restart?
    refute a.outdated
  end

  def test_a_poll_with_outdated_sets_it_and_r_asks_for_a_restart
    a = app.update(poll(outdated: true))
    assert a.outdated
    assert a.update("R").restart?
  end

  def test_a_failed_poll_keeps_outdated
    a = app.update(poll(outdated: true)).update(Wf::Tui::App::Poll.new(entries: nil, now: NOW, error: "boom"))
    assert a.outdated
  end

  def test_a_later_poll_without_outdated_keeps_it
    assert app.update(poll(outdated: true)).update(poll).outdated
  end

  def test_in_the_form_r_is_text
    e = Wf::Views::Inbox::Entry.new(kind: :waiting, run: "r-1", step: "approve", question: "Ship it?",
                                    exits: %w[approve changes], waiting: 1, bound_key_id: "abc123", read_only: false)
    a = app.update(Wf::Tui::App::Poll.new(entries: [e], now: NOW, outdated: true)).update(:enter)
    assert_equal :form, a.mode
    a = a.update("R")
    assert_equal "R", a.text
    refute a.restart?
  end

  def test_r_restarts_from_the_run_view_and_the_runs_list
    a = app.update(poll(outdated: true))
    assert a.update("r").update("R").restart?
  end

  # Frame

  def test_the_top_line_when_outdated_at_80_columns
    assert_equal "wf  owner abc123  /home/me/.wf  #{MESSAGE}", header(app.update(poll(outdated: true)), 80).rstrip
  end

  def test_the_top_line_when_outdated_with_live_runs_at_80_columns
    assert_equal "wf  owner abc123  /home/me/.wf  #{MESSAGE}  live 2",
                 header(app.update(poll(outdated: true, live: 2)), 80).rstrip
  end

  def test_the_top_line_when_outdated_at_40_columns_ends_with_the_message
    line = header(app.update(poll(outdated: true)), 40)
    assert_equal 40, line.length
    assert line.end_with?("  #{MESSAGE}"), line
    assert line.start_with?("wf  "), line
  end

  def test_the_top_line_when_outdated_with_live_runs_at_40_columns_drops_live
    line = header(app.update(poll(outdated: true, live: 2)), 40)
    assert_equal 40, line.length
    assert line.end_with?("  #{MESSAGE}"), line
    refute_includes line, "live"
  end

  def test_the_top_line_is_unchanged_when_not_outdated
    assert_equal "wf  owner abc123  /home/me/.wf  live 2", header(app.update(poll(live: 2)), 80).rstrip
  end

  # The stamp

  def test_the_stamp_changes_when_a_file_under_lib_is_touched_and_not_outside
    with_tmp do |root|
      FileUtils.mkdir_p(File.join(root, "lib/wf/tui"))
      FileUtils.mkdir_p(File.join(root, "exe"))
      FileUtils.mkdir_p(File.join(root, "test"))
      %w[lib/wf.rb lib/wf/tui/app.rb exe/wf exe/other test/x_test.rb README.md].each do |f|
        File.write(File.join(root, f), "x")
        File.utime(NOW - 3600, NOW - 3600, File.join(root, f))
      end
      before = Wf::Tui::CodeStamp.of(root)
      refute_nil before

      %w[test/x_test.rb README.md exe/other].each { |f| File.utime(NOW, NOW, File.join(root, f)) }
      assert_equal before, Wf::Tui::CodeStamp.of(root)

      File.utime(NOW, NOW, File.join(root, "lib/wf/tui/app.rb"))
      assert_operator Wf::Tui::CodeStamp.of(root), :>, before

      File.utime(NOW + 60, NOW + 60, File.join(root, "exe/wf"))
      assert_equal NOW + 60, Wf::Tui::CodeStamp.of(root)
    end
  end

  def test_the_default_root_is_found_from_the_bin_dir
    assert_equal File.dirname(Wf::CLI::BIN_DIR), Wf::Tui::CodeStamp::ROOT
  end

  # The loop

  class Recorder
    attr_reader :frames, :log

    def initialize(log)
      @log = log
      @frames = []
    end

    def size = [8, 120]
    def open = @log << :open
    def close = @log << :close
    def paint(lines) = @frames << lines.map(&:rstrip)
  end

  # Keys from a list, one per wait; each wait advances the fake clock past
  # the interval, so every turn polls.
  class Keys
    def initialize(clock, keys)
      @clock = clock
      @keys = keys
    end

    def next_event(timeout)
      @clock.sleep(timeout)
      @keys.empty? ? :quit : @keys.shift
    end
  end

  def test_a_stamp_that_changes_between_polls_sets_outdated_and_r_closes_the_painter_then_execs
    clock = Wf::FakeClock.new
    with_tmp do |dir|
      store = Wf::Store.new(File.join(dir, ".wf"), clock: clock)
      stamps = [NOW, NOW, NOW + 1]
      stamp = -> { stamps.size > 1 ? stamps.shift : stamps.first }
      log = []
      painter = Recorder.new(log)
      execed = nil
      exec = lambda do |*args|
        log << :exec
        execed = args
      end
      # "R" before the change does nothing; after it, it restarts.
      code = Wf::Tui.run(store: store, owner_key_id: "k", input: Keys.new(clock, ["R", nil, "R", "q"]),
                         painter: painter, clock: clock, interval: 1, stamp: stamp,
                         restart: -> { exec.call({ "A" => "1" }, "ruby", "exe/wf", "tui") })
      assert_equal 0, code
      refute painter.frames.first.first.include?(MESSAGE)
      assert painter.frames.last.first.include?(MESSAGE), painter.frames.last.first
      assert_equal %i[open close exec], log
      assert_equal [{ "A" => "1" }, "ruby", "exe/wf", "tui"], execed
    end
  end

  def test_start_execs_the_original_argv_and_env_after_closing_the_painter
    clock = Wf::FakeClock.new
    with_tmp do |dir|
      store = Wf::Store.new(File.join(dir, ".wf"), clock: clock)
      r, w = IO.pipe
      w.write("R")
      out = StringIO.new
      stamps = [NOW, NOW + 1]
      execed = nil
      exec = lambda do |*args|
        execed = [out.string.end_with?(Wf::Tui::Painter::ALT_OFF), *args]
        w.close
      end
      code = Wf::Tui.start(store: store, owner_key_id: "k", stdin: r, out: out, clock: clock,
                           stamp: -> { stamps.size > 1 ? stamps.shift : stamps.first }, exec: exec,
                           argv: %w[/usr/bin/ruby /x/exe/wf tui], env: { "WF_STATE_DIR" => "/s" })
      assert_equal 0, code
      assert_equal [true, { "WF_STATE_DIR" => "/s" }, "/usr/bin/ruby", "/x/exe/wf", "tui"], execed
    ensure
      r&.close
      w&.close unless w&.closed?
    end
  end
end
