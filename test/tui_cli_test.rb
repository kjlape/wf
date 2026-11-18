# frozen_string_literal: true

require "test_helper"
require "wf/tui"

# `wf tui`: refuses without an owner key; the loop over a scripted input.
class TuiCLITest < Minitest::Test
  def setup
    @tmp = File.realpath(Dir.mktmpdir("wf-tui"))
    @env = { "WF_STATE_DIR" => File.join(@tmp, ".wf"), "XDG_STATE_HOME" => File.join(@tmp, "state") }
    @clock = Wf::FakeClock.new
    @store = Wf::Store.new(@env["WF_STATE_DIR"], clock: @clock)
  end

  def teardown = FileUtils.rm_rf(@tmp)

  def test_without_an_owner_key_it_refuses_with_64_and_never_touches_the_terminal
    out = StringIO.new
    err = StringIO.new
    code = Wf::CLI.start(["tui"], env: @env, cwd: @tmp, out: out, err: err, clock: @clock)
    assert_equal 64, code
    assert_equal "wf: no owner key; run: wf owner init\n", err.string
    assert_equal "", out.string
  end

  def blocked(run)
    @store.append(run, type: "workflow.bound", author: "runner", payload: { "workflow" => "fix", "digest" => "d" })
    @store.append(run, type: "run.started", author: "runner", payload: { "cause" => "start" })
    @store.append(run, type: "step.entered", author: "runner", payload: { "from" => nil, "to" => "build" })
    @store.append(run, type: "run.ended", author: "runner", payload: { "cause" => "blocked", "reason" => "no_ready" })
  end

  # A painter that records frames instead of writing escape codes.
  class Recorder
    attr_reader :frames, :opened, :closed

    def initialize = @frames = []
    def size = [8, 120]
    def open = @opened = true
    def close = @closed = true
    def paint(lines) = @frames << lines
  end

  def test_the_loop_polls_paints_and_quits_on_q
    blocked("r-1")
    @clock.sleep(1)
    blocked("r-2")
    r, w = IO.pipe
    w.write("\e[Bq")
    painter = Recorder.new
    key = Wf::OwnerKey.init!(Wf::OwnerKey.dir(@env))
    code = Wf::Tui.run(store: @store, owner_key_id: key.key_id, input: Wf::Tui::Input.new(r), painter: painter, clock: @clock, interval: 1)
    assert_equal 0, code
    assert painter.opened
    assert painter.closed
    last = painter.frames.last.map(&:rstrip)
    assert_equal "wf  owner #{key.key_id}  #{@store.root}", last.first
    assert_includes last, "  blocked  r-2  build  no_ready"
    assert_includes last, "> blocked  r-1  build  no_ready"
  end

  def test_a_run_that_appears_shows_up_on_the_next_poll
    r, w = IO.pipe
    painter = Recorder.new
    polls = 0
    @clock.on_tick { blocked("r-9") if (polls += 1) == 1 }
    # Each wait advances the fake clock past the interval, then the input ends.
    input = Object.new
    input.define_singleton_method(:next_event) do |timeout|
      @calls = (@calls || 0) + 1
      @clock.sleep(timeout)
      @calls > 1 ? :quit : nil
    end
    input.instance_variable_set(:@clock, @clock)
    Wf::Tui.run(store: @store, owner_key_id: "k", input: input, painter: painter, clock: @clock, interval: 1)
    assert_includes painter.frames.first.map(&:rstrip), "  nothing needs you"
    assert_includes painter.frames.last.map(&:rstrip), "> blocked  r-9  build  no_ready"
  ensure
    r&.close
    w&.close
  end

  def test_start_on_a_real_tty_enters_raw_mode_and_restores_the_terminal
    require "pty"
    master, slave = PTY.open
    master.write("q")
    out = StringIO.new
    code = Wf::Tui.start(store: @store, owner_key_id: "k", stdin: slave, out: out, clock: @clock)
    assert_equal 0, code
    assert out.string.start_with?(Wf::Tui::Painter::ALT_ON)
    assert out.string.end_with?(Wf::Tui::Painter::ALT_OFF)
    assert_match(/(?<!-)icanon/, `stty -a < #{slave.path} 2>/dev/null`)
  ensure
    master&.close
    slave&.close
  end
end
