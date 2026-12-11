# frozen_string_literal: true

require "test_helper"
require "wf/tui"

# tui-v2 06: herdr notifications for new inbox entries, and g on the run view.
class TuiHerdrTest < Minitest::Test
  E = Wf::Views::Inbox::Entry
  V = Wf::Views::Run
  NOW = Time.utc(2026, 11, 18, 12, 0, 0)

  def view(steps, sessions)
    V::View.new(header: V::Header.new(run: "r-1", workflow: "fix", state: :running, step: steps.last.step),
                steps: steps, sessions: sessions, anomalies: [], tail: [], question: nil)
  end

  def step(name, by, human: false) = V::Step.new(step: name, by: by, human: human)

  def run_view(steps, sessions)
    a = Wf::Tui::App.new(owner_key_id: "k", state_dir: "/s")
                    .update(Wf::Tui::App::Poll.new(entries: [E.new(kind: :blocked, run: "r-1", step: "x", reason: "r")], now: NOW))
                    .update("v")
    a.update(Wf::Tui::App::Poll.new(entries: a.entries, now: NOW, view: view(steps, sessions)))
  end

  # App

  def test_g_on_an_agent_step_asks_to_focus_its_tab
    a = run_view([step("build", "dev"), step("review", "reviewer")],
                 [V::Session.new(role: "dev", window: "w1:t2", pane: "w1:p2"),
                  V::Session.new(role: "reviewer", window: "w1:t3")])
    assert_equal Wf::Tui::App::Focus.new(tab: "w1:t2", pane: "w1:p2", run: "r-1", role: "dev"), a.update("g").focus
    assert_equal Wf::Tui::App::Focus.new(tab: "w1:t3", pane: nil, run: "r-1", role: "reviewer"),
                 a.update(:down).update("g").focus
  end

  def test_g_on_a_human_or_script_step_or_one_without_a_session_gives_the_notice
    a = run_view([step("approve", "human owner", human: true), step("verify", "script bin/verify"), step("build", "dev"),
                  step("done", nil)], [])
    assert_equal "no tab for approve", a.update("g").notice
    assert_equal "no tab for verify", a.update(:down).update("g").notice
    assert_equal "no tab for build", a.update(:down).update(:down).update("g").notice
    assert_equal "no tab for done", a.update(:down).update(:down).update(:down).update("g").notice
    assert_nil a.update("g").focus
  end

  def test_focused_and_a_closed_window
    a = run_view([step("build", "dev")], [V::Session.new(role: "dev", window: "w1:t2")]).update("g")
    assert_nil a.update(Wf::Tui::App::Focused.new(text: nil)).focus
    assert_equal "dev's window is closed", a.update(Wf::Tui::App::Focused.new(text: "dev's window is closed")).notice
  end

  def test_the_run_view_help_says_g_tab
    assert_includes Wf::Tui::Frame::RUN_HELP, "g tab"
    assert_operator Wf::Tui::Frame::RUN_HELP.length, :<=, 80
  end

  # The loop, with the fake adapter

  class Recorder
    attr_reader :frames

    def initialize = @frames = []
    def size = [12, 100]
    def open = nil
    def close = nil
    def paint(lines) = @frames << lines.map(&:rstrip)
  end

  # Each wait advances the clock past the interval, runs that turn's hook,
  # and then gives that turn's key; after the last one it quits.
  class Turns
    def initialize(clock, turns)
      @clock = clock
      @turns = turns
    end

    def next_event(timeout)
      @clock.sleep(timeout)
      return :quit if @turns.empty?

      hook, key = @turns.shift
      hook&.call
      key
    end
  end

  def setup
    @tmp = File.realpath(Dir.mktmpdir("wf-tui-herdr"))
    @clock = Wf::FakeClock.new
    @store = Wf::Store.new(File.join(@tmp, ".wf"), clock: @clock)
  end

  def teardown = FileUtils.rm_rf(@tmp)

  def adapter(caps = %w[status notify]) = Wf::Adapters::Fake.new({ "capabilities" => caps }, clock: @clock, post: ->(*) { 0 })

  def blocked(run, step: "build")
    a = ->(type, payload) { @store.append(run, type: type, author: "runner", payload: payload) }
    a.call("workflow.bound", { "workflow" => "fix", "digest" => "d" })
    a.call("run.started", { "cause" => "start" })
    a.call("step.entered", { "from" => nil, "to" => step })
    a.call("run.ended", { "cause" => "blocked", "reason" => "no_ready", "message" => "first\nsecond" })
  end

  def loop_with(adapter, turns, frames: Recorder.new, resolver: nil)
    Wf::Tui.run(store: @store, owner_key_id: "k", input: Turns.new(@clock, turns), painter: frames, clock: @clock,
                adapter: adapter, resolver: resolver)
    frames
  end

  def test_new_entries_notify_once_and_the_first_polls_do_not
    blocked("r-1")
    a = adapter
    loop_with(a, [[-> { blocked("r-2") }, nil], [nil, nil], [nil, nil]])
    assert_equal 1, a.notifications.size
    n = a.notifications.first
    assert_equal "wf: r-2 blocked", n[:title]
    assert_match(/\Abuild: /, n[:body])
  end

  def test_a_new_step_of_the_same_run_notifies_again
    a = adapter
    loop_with(a, [[-> { blocked("r-1", step: "build") }, nil], [-> { blocked("r-1", step: "deliver") }, nil], [nil, nil]])
    assert_equal ["build", "deliver"], a.notifications.map { |n| n[:body].split(":").first }
  end

  def test_a_notify_error_does_not_stop_the_loop
    a = adapter
    a.define_singleton_method(:notify) { |**| raise Wf::Adapter::Error, "herdr: down" }
    frames = loop_with(a, [[-> { blocked("r-1") }, nil], [-> { blocked("r-2") }, nil], [nil, nil]])
    assert(frames.frames.last.any? { |l| l.include?("r-2") })
  end

  def test_an_adapter_without_notify_is_never_called
    a = adapter(%w[status])
    called = false
    a.define_singleton_method(:notify) { |**| called = true }
    loop_with(a, [[-> { blocked("r-1") }, nil], [nil, nil]])
    refute called
  end

  # A run at an agent step, its dev in window t1 (pane p1); mux: what its
  # workflow.bound records.
  def a_run_with_dev(mux: nil)
    a = ->(type, payload) { @store.append("r-1", type: type, author: "runner", payload: payload) }
    a.call("workflow.bound", { "workflow" => "fix", "digest" => "d", "mux" => mux }.compact)
    a.call("run.started", { "cause" => "start" })
    a.call("step.entered", { "from" => nil, "to" => "build" })
    a.call("session.opened", { "role" => "dev", "tab_id" => "t1", "pane_id" => "p1" })
    a.call("turn.started", { "role" => "dev", "turn" => 1 })
    a.call("run.ended", { "cause" => "blocked", "reason" => "no_ready" })
  end

  def g_frames(resolver, adapter: nil) = loop_with(adapter, [[nil, "v"], [nil, nil], [nil, "g"], [nil, nil]], resolver: resolver)

  def test_the_loop_focuses_through_the_run_s_mux_or_says_the_window_is_closed
    a_run_with_dev
    fake = Wf::Adapters::Fake.new({ "capabilities" => %w[status notify], "open_tabs" => ["t1"] }, clock: @clock, post: ->(*) { 0 })
    asked = []
    resolver = ->(mux) { (asked << mux) && fake }
    g_frames(resolver)
    assert_equal ["t1"], fake.focused
    assert_equal [{ kind: :herdr, socket: nil }], asked
    fake.close(Wf::Adapter::Handle.new("t1", nil))
    frames = g_frames(resolver)
    assert_equal ["t1"], fake.focused
    assert(frames.frames.any? { |f| f.last == "dev's window is closed" })
  end

  # Cycle multiplexers 03: g follows the run's own mux and server, not the
  # TUI's adapter, with the run in the handle.
  def test_g_on_a_run_recorded_with_another_mux_asks_that_mux_with_the_run_in_the_handle
    a_run_with_dev(mux: { "kind" => "tmux", "socket" => "wf-x" })
    host = Wf::Adapters::Fake.new({ "open_tabs" => ["t1"] }, clock: @clock, post: ->(*) { 0 })
    theirs = Wf::Adapters::Fake.new({ "open_tabs" => ["t1"] }, clock: @clock, post: ->(*) { 0 })
    handles = []
    theirs.define_singleton_method(:focus) { |h| (handles << h.to_a) && nil }
    g_frames(->(mux) { mux == { kind: :tmux, socket: "wf-x" } ? theirs : host }, adapter: host)
    assert_equal [["t1", "p1", "r-1"]], handles
    assert_empty host.focused
  end

  def test_g_without_a_resolver_says_there_is_no_multiplexer_here
    a_run_with_dev
    frames = g_frames(nil, adapter: adapter)
    assert(frames.frames.any? { |f| f.last == "no multiplexer here" })
  end

  def test_g_on_a_mux_that_cannot_focus_yet_says_so
    a_run_with_dev(mux: { "kind" => "tmux" })
    stub = Wf::Adapters::Fake.new({ "open_tabs" => ["t1"] }, clock: @clock, post: ->(*) { 0 })
    stub.define_singleton_method(:focus) { |_| raise NotImplementedError }
    frames = g_frames(->(_) { stub })
    assert(frames.frames.any? { |f| f.last == "wf: mux :tmux can't focus yet" })
  end

  def test_g_on_a_mux_wf_has_not_built_shows_the_registry_s_error
    a_run_with_dev(mux: { "kind" => "nope" })
    resolver = ->(mux) { Wf::Muxes.build(mux[:kind], env: {}, invocation_dir: @tmp) }
    frames = g_frames(resolver)
    assert(frames.frames.any? { |f| f.last.to_s.start_with?("wf: mux :nope is not built yet") })
  end

  # Cycle multiplexers 08: the TUI inside tmux, against a scripted tmux.

  # Answers list-panes with pane, list-clients with clients and
  # display-message -p with socket_path; records every call.
  class TmuxShell
    attr_reader :calls

    def initialize(pane: "r-1|123|bash", clients: "", socket_path: "/tmp/tmux-1000/default")
      @answers = { "list-panes" => "#{pane}\n", "list-clients" => clients, "display-message" => "#{socket_path}\n" }
      @calls = []
    end

    def call(*args, stdin: nil, env: nil) # rubocop:disable Lint/UnusedMethodArgument
      @calls << args
      [@answers[cmd(args)].to_s, "", 0]
    end

    def cmd(args) = args.first == "-L" ? args[2] : args.first
    def cmds = calls.map { |c| cmd(c) }
  end

  def tmux(shell, env: {}, socket: nil, host: false)
    Wf::Adapters::Tmux.new(env: env, invocation_dir: @tmp, socket: socket, shell: shell, host: host)
  end

  def test_g_on_a_tmux_run_outside_tmux_shows_the_attach_command
    a_run_with_dev(mux: { "kind" => "tmux", "socket" => "wf-x" })
    shell = TmuxShell.new
    frames = g_frames(->(mux) { tmux(shell, socket: mux[:socket]) })
    assert(frames.frames.any? { |f| f.last == "tmux -L wf-x attach -t t1" }, frames.frames.map(&:last).inspect)
    refute_includes shell.cmds, "switch-client"
  end

  def test_g_on_a_tmux_run_on_the_tuis_server_switches_and_shows_no_notice
    a_run_with_dev(mux: { "kind" => "tmux" })
    shell = TmuxShell.new
    env = { "TMUX" => "/tmp/tmux-1000/default,1,0", "TMUX_PANE" => "%1" }
    frames = g_frames(->(_) { tmux(shell, env: env) })
    assert_includes shell.calls, ["switch-client", "-t", "t1"]
    refute(frames.frames.any? { |f| f.last.to_s.start_with?("tmux") })
  end

  def test_g_on_a_tmux_window_tagged_for_another_run_says_it_is_closed
    a_run_with_dev(mux: { "kind" => "tmux" })
    shell = TmuxShell.new(pane: "r-other|123|bash")
    frames = g_frames(->(_) { tmux(shell) })
    assert(frames.frames.any? { |f| f.last == "dev's window is closed" })
    assert_equal ["list-panes"], shell.cmds
  end

  def test_a_tui_inside_tmux_notifies_every_attached_client
    shell = TmuxShell.new(clients: "/dev/pts/4\n")
    host = tmux(shell, env: { "TMUX" => "/tmp/tmux-1000/default,1,0" }, host: true)
    loop_with(host, [[-> { blocked("r-2") }, nil], [nil, nil]])
    shown = shell.calls.select { |c| c.first == "display-message" }
    assert_equal 1, shown.size
    assert_equal ["display-message", "-c", "/dev/pts/4", "-d", "5000"], shown.first[0, 5]
    assert_match(/\Awf: r-2 blocked: build: /, shown.first.last)
  end
end
