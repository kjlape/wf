# frozen_string_literal: true

require "test_helper"
require "wf/tui"

# Trust and step hooks 11: the TUI quit before it could say which runs trusting
# a workflow started. The terminal says it, as `wf trust` does, once the
# screen is restored.
class TuiQuitTest < Minitest::Test
  include WfTestHelpers

  Painter = Wf::Tui::Painter

  def outcome(state, run: nil, why: nil, project: "acme/storefront", request: "a button")
    Wf::Waiting::Start::Outcome.new(project: project, workflow: "fix", request: request, state: state, run: run, why: why,
                                    mine: true)
  end

  def setup
    @out = StringIO.new
    @err = StringIO.new
    @stdin, @keys = IO.pipe
  end

  def teardown = [@stdin, @keys].each(&:close)

  # The runs trusting a workflow starts; its digest -> what became of them.
  def waiting_runs(&start) = Wf::Tui::WaitingRuns.new({}, clock: Wf::FakeClock.new, start: start)

  def tui(waiting, **more)
    with_tmp do |dir|
      clock = Wf::FakeClock.new
      code = Wf::Tui.start(store: Wf::Store.new(File.join(dir, ".wf"), clock: clock), owner_key_id: "k", stdin: @stdin,
                           out: @out, err: @err, clock: clock, waiting: waiting, **more)
      assert_equal 0, code
    end
  end

  # Real threads, on no clock of ours.
  def poll_until
    sleep 0.005 until yield
    true
  end

  def restored? = @out.string.include?(Painter::ALT_OFF)

  # What the terminal shows once the screen is restored.
  def printed
    assert_equal 1, @out.string.scan(Painter::ALT_OFF).size
    @out.string.split(Painter::ALT_OFF, 2).last
  end

  # What is printed when the key comes while the runs are being started, which
  # ends once the screen is restored.
  def left(key = "q", **more)
    go = Queue.new
    waiting = waiting_runs { go.pop && yield }
    waiting.start("x")
    @keys.write(key)
    releaser = Thread.new { poll_until { restored? } && go << true }
    tui(waiting, **more)
    releaser.join
    printed
  end

  def test_quitting_says_which_run_started
    assert_equal "wf: r-3f2a started in the daemon (acme/storefront, fix)\n" \
                 "wf: follow it with: wf show r-3f2a@acme/storefront, or wf tui\n",
                 left { [outcome(:started, run: "r-3f2a")] }
    assert_empty @err.string
  end

  def test_quitting_says_which_runs_started_and_which_did_not
    said = left do
      [outcome(:failed, why: "no workflow :fxi", request: "un botón\e"), outcome(:started, run: "r-1"),
       outcome(:started, run: "r-2", project: "example/app"), outcome(:outdated)]
    end
    assert_equal <<~SAID, said.dup.force_encoding("UTF-8")
      wf: r-1 started in the daemon (acme/storefront, fix)
      wf: r-2 started in the daemon (example/app, fix)
      wf: follow them with: wf tui
      wf: not started (acme/storefront, fix "un botón\\u{1B}"): no workflow :fxi
      wf: not started (acme/storefront, fix "a button"): its workflow has changed since
    SAID
  end

  def test_quitting_without_a_daemon_says_how_many_wait_for_it
    assert_equal "wf: 2 waiting runs start once the daemon runs (wf daemon start)\n",
                 left { [outcome(:waiting), outcome(:waiting)] }
  end

  def test_quitting_says_an_error_on_stderr
    assert_empty left { raise Wf::Waiting::Busy, "wf: the lock is held by \xFF\nand more" }
    assert_equal "wf: the lock is held by \xFF\nand more\n".b, @err.string.b
  end

  def test_quitting_with_nothing_started_says_nothing
    assert_empty left { [] }
    assert_empty @err.string
  end

  def test_restarting_says_it_before_the_new_tui_starts
    stamps = [1, 2]
    said = nil
    left("R", stamp: -> { stamps.size > 1 ? stamps.shift : stamps[0] }, argv: %w[wf tui],
              exec: ->(*) { said = printed }) { [outcome(:waiting)] }
    assert_equal "wf: 1 waiting run starts once the daemon runs (wf daemon start)\n", said
    assert_equal said, printed, "said twice"
  end

  def test_what_the_tui_showed_is_not_said_again
    waiting = waiting_runs { |run| [outcome(:started, run: run)] }
    waiting.start("r-1")
    waiting.wait
    waiting.start("r-2") # its notice waits for the first one's to go
    waiting.wait
    key = Thread.new { poll_until { @out.string.include?("trusted; started r-1") } && @keys.write("q") }
    tui(waiting)
    key.join
    assert_equal "wf: r-2 started in the daemon (acme/storefront, fix)\n" \
                 "wf: follow it with: wf show r-2@acme/storefront, or wf tui\n", printed
  end

  # What's known by then is said; what is still being started can't be.
  def test_ctrl_c_ends_the_wait
    main = Thread.current
    go = Queue.new
    first = nil
    waiting = waiting_runs do |run|
      first = Thread.current if run == "r-1"
      go.pop
      run == "r-1" ? [outcome(:started, run: run)] : Queue.new.pop
    end
    waiting.start("r-1")
    waiting.start("r-2")
    @keys.write("q")
    ctrl_c = Thread.new do
      poll_until { restored? }
      2.times { go << true }
      poll_until { first }
      first.join
      poll_until { main.stop? }
      main.raise(Interrupt)
    end
    tui(waiting)
    ctrl_c.join
    assert_equal "wf: r-1 started in the daemon (acme/storefront, fix)\n" \
                 "wf: follow it with: wf show r-1@acme/storefront, or wf tui\n", printed
    assert_empty @err.string
  end
end
