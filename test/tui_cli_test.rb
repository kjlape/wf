# frozen_string_literal: true

require "test_helper"
require "wf/tui"

# `wf tui`: refuses without an owner key; the loop over a scripted input.
class TuiCLITest < Minitest::Test
  include WfTestHelpers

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

  # Trust and step hooks 11: what `wf tui` hands the TUI.
  def test_the_workflow_review_counts_the_runs_that_wait_for_it
    Wf::OwnerKey.init!(Wf::OwnerKey.dir(@env))
    File.write(path = File.join(@tmp, "workflow.rb"), "# v1\n")
    waiting = Wf::Waiting.new(@env, clock: Wf::Clock.new)
    origin(@tmp, "example/app")
    waiting.keep(root: @store.root, project: "example/app", dir: @tmp, workflow: "fix", request: "a button", inputs: {},
                 bundle: Wf::Bundle.read(path))
    r, w = IO.pipe
    w.write("ttq")
    out = StringIO.new
    assert_equal 0, Wf::CLI.start(["tui"], env: @env, cwd: @tmp, stdin: r, out: out, err: StringIO.new)
    assert_includes out.string, "trusting this starts 1 waiting run"
    assert Wf::Trust.from_env(@env).trusted?(Wf::Trust.digest("# v1\n"))
    assert_equal "waiting", waiting.requests[0]["runs"][0]["state"] # no daemon runs
  ensure
    r&.close
    w&.close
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

    def initialize(size = [8, 120])
      @frames = []
      @size = size
    end

    def size = @size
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

  def test_a_dismissed_run_is_not_on_the_inbox_screen
    key = Wf::OwnerKey.init!(Wf::OwnerKey.dir(@env))
    @store.append("r-1", type: "workflow.bound", author: "runner", payload: { "workflow" => "fix", "digest" => "d" })
    @store.append("r-1", type: "principal.bound", author: "runner",
                         payload: { "role" => "owner", "key_id" => key.key_id, "public_key" => key.public_key })
    @store.append("r-1", type: "run.ended", author: "runner", payload: { "cause" => "blocked", "reason" => "no_ready" })
    blocked("r-2")
    Wf::CLI.start(["dismiss", "r-1"], env: @env, cwd: @tmp, out: StringIO.new, err: StringIO.new, clock: @clock)
    r, w = IO.pipe
    w.write("q")
    painter = Recorder.new
    Wf::Tui.run(store: @store, owner_key_id: key.key_id, input: Wf::Tui::Input.new(r), painter: painter, clock: @clock, interval: 1)
    last = painter.frames.last.map(&:rstrip)
    assert_includes last, "> blocked  r-2  build  no_ready"
    refute(last.any? { |l| l.include?("r-1") })
  ensure
    r&.close
    w&.close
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

  def owner_turn(store, key)
    a = ->(type, payload) { store.append("r-1", type: type, author: "runner", payload: payload) }
    a.call("workflow.bound", { "workflow" => "gated", "digest" => "d" })
    a.call("run.started", { "cause" => "start" })
    a.call("principal.bound", { "role" => "owner", "key_id" => key.key_id, "public_key" => key.public_key })
    a.call("step.entered", { "from" => nil, "to" => "approve", "trigger" => "start", "turn" => 0,
                             "exits" => %w[approve changes] })
    a.call("turn.started", { "role" => "owner", "turn" => 1, "prompt_ref" => store.put_blob("Deliver it?") })
  end

  # Enter opens the form, tab picks "changes", the text is typed, ctrl-s
  # submits, q quits: the same event `wf answer changes Rename copyBtn.` appends.
  def test_answering_from_the_tui_appends_the_event_wf_answer_would
    key = Wf::OwnerKey.init!(Wf::OwnerKey.dir(@env))
    owner_turn(@store, key)
    cli_env = @env.merge("WF_STATE_DIR" => File.join(@tmp, "cli", ".wf"))
    cli_store = Wf::Store.new(cli_env["WF_STATE_DIR"], clock: Wf::FakeClock.new)
    owner_turn(cli_store, key)

    r, w = IO.pipe
    w.write("\r\tRename copyBtn.\x13q")
    painter = Recorder.new
    code = @store.hold_run("r-1") do
      Wf::Tui.run(store: @store, owner_key_id: key.key_id, key: key, input: Wf::Tui::Input.new(r), painter: painter,
                  clock: @clock, interval: 1)
    end
    assert_equal 0, code
    cli_code = cli_store.hold_run("r-1") do
      Wf::Answer.new(env: cli_env, cwd: @tmp, clock: Wf::FakeClock.new)
                .call(%w[changes Rename copyBtn.], out: StringIO.new, err: StringIO.new)
    end
    assert_equal 0, cli_code

    lines = [@store, cli_store].map { |s| File.readlines(s.events_path("r-1")).last }
    assert_equal lines.last, lines.first
    assert_equal "step.reported", JSON.parse(lines.first)["type"]
    assert(painter.frames.any? { |f| f.map(&:rstrip).include?("answer  r-1  approve") }, "the form was shown")
    refute(painter.frames.last.any? { |l| l.include?("waiting  r-1") }, "the entry is gone after the answer")
  ensure
    r&.close
    w&.close
  end

  def test_a_rejected_answer_stays_on_screen_and_records_nothing
    key = Wf::OwnerKey.init!(Wf::OwnerKey.dir(@env))
    owner_turn(@store, key)
    other = Wf::OwnerKey.init!(File.join(@tmp, "other"))
    before = File.readlines(@store.events_path("r-1")).size
    r, w = IO.pipe
    w.write("\r\x13")
    w.close
    painter = Recorder.new([20, 200])
    @store.hold_run("r-1") do
      Wf::Tui.run(store: @store, owner_key_id: key.key_id, key: other, input: Wf::Tui::Input.new(r), painter: painter,
                  clock: @clock, interval: 1)
    end
    assert_equal before, File.readlines(@store.events_path("r-1")).size
    shown = painter.frames.map { |f| f.map(&:rstrip) }.select { |f| f.include?("answer  r-1  approve") }.last
    assert(shown.any? { |l| l.include?("is not the key bound to run r-1") })
    assert_includes shown, "wf: nothing was recorded."
  ensure
    r&.close
  end

  # v opens the run view, the loop polls it, enter loads the step's result
  # blob into the pager, esc twice goes back to the inbox, q quits.
  def test_the_loop_shows_a_run_view_and_its_result_in_the_pager
    @store.append("r-1", type: "workflow.bound", author: "runner", payload: { "workflow" => "fix", "digest" => "d" })
    @store.append("r-1", type: "run.started", author: "runner", payload: { "cause" => "start" })
    @store.append("r-1", type: "step.entered", author: "runner",
                         payload: { "from" => nil, "to" => "verify", "trigger" => "start", "turn" => 0, "script" => true })
    review = (1..30).map { |i| "finding #{i}" }.join("\n")
    @store.append("r-1", type: "step.reported", author: "runner",
                         payload: { "step" => "verify", "exit" => "escalate", "text_ref" => @store.put_blob(review) })
    @store.append("r-1", type: "run.ended", author: "runner", payload: { "cause" => "blocked", "reason" => "exit_escalate" })
    r, w = IO.pipe
    w.write("v\r\e[4~")
    w.close
    painter = Recorder.new([12, 80])
    Wf::Tui.run(store: @store, owner_key_id: "k", input: Wf::Tui::Input.new(r), painter: painter, clock: @clock, interval: 1)
    frames = painter.frames.map { |f| f.map(&:rstrip) }
    assert(frames.any? { |f| f.include?("run:      r-1 (workflow fix)") }, "the run view was shown")
    assert(frames.any? { |f| f.include?("finding 1") }, "the pager opened at the top")
    assert_includes frames.last, "finding 30", "end reaches the last line"
  ensure
    r&.close
  end

  # Cycle multiplexers 09: inside tmux, with no daemon, n and y open their
  # command in a new window of the TUI's own session. tmux is a script on
  # PATH that logs each call (with the TMUX it saw) and answers as tmux 3.7b.
  # It must come first on this process's PATH, which is where Open3 finds
  # tmux; TMUX names a socket in the test's own directory, so no real tmux
  # could reach a server (D14).
  FAKE_TMUX = <<~'SH'
    #!/bin/sh
    echo "TMUX=$TMUX PANE=$TMUX_PANE | $*" >> "$(dirname "$0")/calls.log"
    case "$1" in
      -V) echo "tmux 3.7b" ;;
      display-message) echo '$7' ;;
      new-window)
        while [ "$1" != "-c" ]; do shift; done
        echo "\$7 @12 %20 $2" ;;
    esac
  SH

  # Yields the CLI and -> the logged calls.
  def inside_tmux
    bin = File.join(@tmp, "bin")
    FileUtils.mkdir_p(bin)
    File.write(File.join(bin, "tmux"), FAKE_TMUX)
    File.chmod(0o755, File.join(bin, "tmux"))
    path = "#{bin}:#{ENV.fetch("PATH")}"
    env = @env.merge("TMUX" => "#{@tmp}/tmux-socket,4242,0", "TMUX_PANE" => "%3", "PATH" => path,
                     "WF_BIN_DIR" => "/opt/wf/exe")
    saved = ENV.fetch("PATH")
    ENV["PATH"] = path
    yield Wf::CLI.new(env: env, cwd: @tmp, out: StringIO.new, err: StringIO.new, clock: @clock),
          -> { File.readlines(File.join(bin, "calls.log"), chomp: true) }
  ensure
    ENV["PATH"] = saved if saved
  end

  def test_n_inside_tmux_opens_wf_run_in_a_window_of_the_tuis_session
    inside_tmux { |cli, calls| check_n(cli, calls) }
  end

  def check_n(cli, calls)
    r = cli.send(:tui_start, "fix", "do it")
    refute_kind_of Wf::Tui::StartRun::Rejected, r, r.respond_to?(:message) && r.message
    assert_equal Wf::Tui::StartRun::Ok.new(workflow: "fix", tab: "@12", word: "window"), r
    log = calls.call
    assert(log.all? { |l| l.start_with?("TMUX=#{@tmp}/tmux-socket,4242,0 PANE=%3 | ") }, log.join("\n"))
    cmds = log.map { |l| l.split(" | ", 2).last }
    assert_equal "display-message -p -t %3 \#{session_id}", cmds[1]
    assert_equal "new-window -d -t $7: -n wf run fix -c #{@tmp} -e WF_STATE_DIR=#{@env["WF_STATE_DIR"]} " \
                 "-e XDG_STATE_HOME=#{@env["XDG_STATE_HOME"]} -P -F \#{session_id} \#{window_id} \#{pane_id} " \
                 "\#{pane_current_path}", cmds[2]
    assert_equal "send-keys -t %20 -l export PATH='#{cli.instance_variable_get(:@env)["PATH"]}'; " \
                 "'/opt/wf/exe/wf' run 'fix' 'do it'", cmds[3]
    assert_equal "send-keys -t %20 Enter", cmds[4]
    assert_equal "started wf run fix in window @12",
                 Wf::Tui::App.new(owner_key_id: "k", state_dir: "/s").update(:noop)
                   .then { |a| a.with(submit: Wf::Tui::App::Submit.new(run: nil, exit: "fix", text: "x", kind: :start)) }
                   .update(Wf::Tui::App::Answered.new(r)).notice
  end

  STALE = <<~RUBY
    script :check, run: "exit 1"
    human :owner

    workflow :fix do
      step :check, by: :check
    end
  RUBY

  def test_y_inside_tmux_opens_wf_resume_in_a_window_of_the_tuis_session
    File.write(File.join(@tmp, "workflow.rb"), STALE)
    env = @env.merge("XDG_CONFIG_HOME" => File.join(@tmp, "config"), "HOME" => @tmp)
    @env = env
    Wf::Trust.from_env(env).trust!(Wf::Loader.digest(STALE))
    Wf::OwnerKey.init!(Wf::OwnerKey.dir(env))
    fake = Wf::Adapters::Fake.new({}, clock: Wf::FakeClock.new, post: ->(*) { 0 })
    assert_equal 1, Wf::CLI.start(%w[run fix two], env: env, cwd: @tmp, out: StringIO.new, err: StringIO.new,
                                                   clock: Wf::FakeClock.new, adapter: fake)
    run = @store.runs.first
    path = @store.events_path(run)
    lines = File.readlines(path)
    File.write(path, lines.take(lines.index { |l| JSON.parse(l)["type"] == "step.entered" } + 1).join)

    inside_tmux { |cli, calls| check_y(cli, calls, run) }
  end

  def check_y(cli, calls, run)
    stores = Wf::Stores.for(Wf::Project.resolve(cwd: @tmp, env: @env), env: @env, clock: @clock)
    r = cli.send(:tui_resume, stores, run)
    refute_kind_of Wf::Tui::StartRun::Rejected, r, r.respond_to?(:message) && r.message
    assert_equal Wf::Tui::StartRun::ResumeOk.new(run: run, tab: "@12", word: "window"), r
    cmds = calls.call.map { |l| l.split(" | ", 2).last }
    assert_equal "display-message -p -t %3 \#{session_id}", cmds[1]
    assert cmds[2].start_with?("new-window -d -t $7: -n wf resume #{run} -c #{@tmp} -e WF_STATE_DIR="), cmds[2]
    assert cmds[3].end_with?("; '/opt/wf/exe/wf' resume '#{run}'"), cmds[3]
    assert_equal "resuming #{run} in window @12", Wf::Tui.resume_notice(->(_) { r }, run)
  end
end
