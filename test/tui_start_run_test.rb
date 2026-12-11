# frozen_string_literal: true

require "test_helper"
require "open3"
require "wf/tui"

# tui-v2 05: n starts a run from the TUI, in its own herdr tab.
class TuiStartRunTest < Minitest::Test
  include WfTestHelpers

  NOW = Time.utc(2026, 11, 18, 12, 0, 0)

  def app
    Wf::Tui::App.new(owner_key_id: "k", state_dir: "/s").update(Wf::Tui::App::Poll.new(entries: [], now: NOW))
  end

  def start_form(names = %w[fix gated cycle], error: nil)
    app.update("n").update(Wf::Tui::App::Workflows.new(names: names, error: error))
  end

  def frame(a, width: 80, height: 12) = Wf::Tui::Frame.build(a, width: width, height: height).map(&:rstrip)
  def type(a, s) = s.chars.reduce(a) { |x, c| x.update(c) }

  # App

  def test_n_asks_for_the_workflows_and_opens_the_start_form
    a = app.update("n")
    assert a.workflows
    f = start_form
    refute f.workflows
    assert_equal :form, f.mode
    assert_equal :start, f.form.kind
    assert_equal %w[fix gated cycle], f.form.exits
    lines = frame(f)
    assert_includes lines, "new run"
    assert_includes lines, "workflow:  [fix]  gated   cycle"
    assert_equal Wf::Tui::Frame::START_HELP, lines.last
  end

  def test_n_on_the_runs_list_too_and_esc_goes_back_there
    a = app.update("r").update("n").update(Wf::Tui::App::Workflows.new(names: %w[fix], error: nil))
    assert_equal :form, a.mode
    assert_equal :runs, a.update(:escape).mode
  end

  def test_ctrl_s_asks_for_a_start_with_the_chosen_workflow_and_the_request
    a = type(start_form.update(:tab), "Fix the bug").update(:submit)
    assert_equal Wf::Tui::App::Submit.new(run: nil, exit: "gated", text: "Fix the bug", kind: :start), a.submit
  end

  def test_an_empty_request_stays_on_the_form_with_the_message
    a = type(start_form, "  ").update(:submit)
    assert_nil a.submit
    assert_equal :form, a.mode
    assert_equal "the request is empty", a.form.message
  end

  def test_esc_cancels
    a = type(start_form, "x").update(:escape)
    assert_equal :inbox, a.mode
    assert_nil a.form
  end

  def test_an_untrusted_workflow_refuses_the_form
    a = app.update("n").update(Wf::Tui::App::Workflows.new(names: nil, error: nil, untrusted: true))
    assert_equal :inbox, a.mode
    assert_equal "workflow.rb not trusted; t reviews", a.notice
  end

  def test_a_load_error_is_the_forms_message_verbatim_and_nothing_can_start
    a = start_form([], error: "wf: workflow.rb:3: undefined method 'stp'")
    assert_equal :form, a.mode
    assert_includes frame(a), "wf: workflow.rb:3: undefined method 'stp'"
    a = type(a, "x").update(:submit)
    assert_nil a.submit
    assert_equal "wf: workflow.rb:3: undefined method 'stp'", a.form.message
  end

  def test_an_ok_names_the_tab
    a = type(start_form, "x").update(:submit)
    ok = a.update(Wf::Tui::App::Answered.new(Wf::Tui::StartRun::Ok.new(workflow: "fix", tab: "w1:t3")))
    assert_equal :inbox, ok.mode
    assert_equal "started wf run fix in tab w1:t3", ok.notice
    no = a.update(Wf::Tui::App::Answered.new(Wf::Tui::StartRun::Rejected.new(message: "herdr is not running")))
    assert_equal :form, no.mode
    assert_equal "herdr is not running", no.form.message
  end

  # Declared inputs (workflow :update, inputs: [:pr]): a field each.

  def needs_form
    app.update("n").update(Wf::Tui::App::Workflows.new(names: %w[update fix], error: nil,
                                                       inputs: { "update" => %w[pr why] }))
  end

  def test_a_workflows_declared_inputs_are_fields_above_the_request_the_first_one_focused
    f = type(needs_form, "918")
    assert_equal({ "pr" => "918" }, f.form.values)
    assert_equal "", f.text
    lines = frame(f, height: 16)
    assert_includes lines, "pr:   918_"
    assert_includes lines, "why:"
  end

  def test_enter_and_down_go_to_the_next_field_up_goes_back_and_the_request_takes_newlines
    f = type(type(needs_form, "91").update(:enter), "stale").update(:down)
    f = type(f, "bring it").update(:enter)
    f = type(f, "up to date").update(:up)
    f = type(f.update(:backspace), "s")
    assert_equal({ "pr" => "91", "why" => "stals" }, f.form.values)
    assert_equal "bring it\nup to date", f.text
    assert_includes frame(f, height: 16), "why:  stals_"
  end

  def test_ctrl_s_puts_the_fields_first_as_input_lines
    f = type(type(needs_form, "918").update(:enter), "stale").update(:enter)
    a = type(f, "bring #918 up to date").update(:submit)
    assert_equal Wf::Tui::App::Submit.new(run: nil, exit: "update",
                                          text: "--input pr=918\n--input why=stale\nbring #918 up to date", kind: :start),
                 a.submit
  end

  def test_a_blank_field_stays_on_the_form_and_says_which
    a = type(type(needs_form, " ").update(:down).update(:down), "req").update(:submit)
    assert_nil a.submit
    assert_equal "pr and why are required", a.form.message
  end

  def test_tab_to_a_workflow_with_no_inputs_drops_the_fields_and_types_into_the_request
    f = type(needs_form, "918").update(:tab)
    f = type(f, "fix it")
    assert_equal "fix it", f.text
    refute(frame(f, height: 16).any? { |l| l.start_with?("pr:") })
    a = f.update(:submit)
    assert_equal "fix it", a.submit.text
    back = type(f.update(:tab), "1")
    assert_equal({ "pr" => "9181" }, back.form.values)
  end

  def test_help_lines_say_n_new_run
    assert_includes Wf::Tui::Frame::HELP, "n new run"
    assert_includes Wf::Tui::Frame::BLOCKED_HELP, "n new run"
    assert_includes Wf::Tui::Frame::RUNS_HELP, "n new run"
    [Wf::Tui::Frame::HELP, Wf::Tui::Frame::BLOCKED_HELP, Wf::Tui::Frame::RUNS_HELP].each do |h|
      assert_operator h.length, :<=, 80, h
    end
  end

  # Loading

  def test_workflows_load_as_wf_run_loads_them_in_file_order
    with_tmp do |dir|
      source = "agent :dev, launch: 'claude'\nworkflow(:zeta) { step :b, by: :dev, prompt: 'x' }\n" \
               "workflow(:alpha) { step :b, by: :dev, prompt: 'x' }\n"
      path = File.join(dir, "workflow.rb")
      File.write(path, source)
      trust = Wf::Trust.new(File.join(dir, "trust"))
      assert_equal Wf::Tui::App::Workflows.new(names: nil, error: nil, untrusted: true), Wf::Tui::StartRun.workflows(path, trust)
      trust.trust!(Wf::Trust.digest(source))
      assert_equal %w[zeta alpha], Wf::Tui::StartRun.workflows(path, trust).names
      File.write(path, "workflow(:x\n")
      trust.trust!(Wf::Trust.digest(File.read(path)))
      w = Wf::Tui::StartRun.workflows(path, trust)
      assert_equal [], w.names
      refute_nil w.error
      File.delete(path)
      assert_match(/workflow.rb not found/, Wf::Tui::StartRun.workflows(path, trust).error)
    end
  end

  def test_workflows_say_which_inputs_each_declares
    with_tmp do |dir|
      source = "agent :dev, launch: 'claude'\nworkflow(:fix) {}\nworkflow(:update, inputs: [:pr]) {}\n"
      path = File.join(dir, "workflow.rb")
      File.write(path, source)
      trust = Wf::Trust.new(File.join(dir, "trust"))
      trust.trust!(Wf::Trust.digest(source))
      w = Wf::Tui::StartRun.workflows(path, trust)
      assert_equal %w[fix update], w.names
      assert_equal({ "fix" => [], "update" => %w[pr] }, w.inputs)
    end
  end

  # Starting it, with the fake adapter

  def fake = Wf::Adapters::Fake.new({}, clock: Wf::FakeClock.new, post: ->(*) { 0 })

  def test_a_start_launches_once_with_the_label_cwd_and_quoted_command
    adapter = fake
    r = Wf::Tui::StartRun.call(workflow: "fix", request: "it's \"broken\"\nsee $HOME", cwd: "/repo",
                               env: { "PATH" => "/bin", "WF_STATE_DIR" => "/s", "WF_ROLE" => "dev", "OTHER" => "x" },
                               adapter: adapter, bin: "/opt/wf/exe")
    assert_equal Wf::Tui::StartRun::Ok.new(workflow: "fix", tab: "fake-tab-1"), r
    assert_equal 1, adapter.launches.size
    l = adapter.launches.first
    assert_equal "wf run fix", l[:label]
    assert_equal "/repo", l[:cwd]
    assert_equal({ "PATH" => "/bin", "WF_STATE_DIR" => "/s" }, l[:env])
    assert l[:command].start_with?("'/opt/wf/exe/wf' run 'fix' "), l[:command]
  end

  def test_the_quoted_request_survives_the_shell
    with_tmp do |dir|
      stub = File.join(dir, "wf")
      File.write(stub, "#!/bin/sh\nfor a in \"$@\"; do printf '<%s>\\n' \"$a\"; done\n")
      File.chmod(0o755, stub)
      adapter = fake
      request = "it's \"broken\"\nsee $HOME `id` \\ done"
      Wf::Tui::StartRun.call(workflow: "fix", request: request, cwd: dir, env: {}, adapter: adapter, bin: dir)
      out, st = Open3.capture2("/bin/sh", "-c", adapter.launches.first[:command])
      assert st.success?
      assert_equal "<run>\n<fix>\n<#{request}>\n", out
    end
  end

  # Decoupling 04: leading --input lines in the request are named inputs.
  def test_leading_input_lines_become_input_flags
    with_tmp do |dir|
      stub = File.join(dir, "wf")
      File.write(stub, "#!/bin/sh\nfor a in \"$@\"; do printf '<%s>\\n' \"$a\"; done\n")
      File.chmod(0o755, stub)
      adapter = fake
      request = "--input pr=123\n--input who=it's me\naddress the review"
      Wf::Tui::StartRun.call(workflow: "fix", request: request, cwd: dir, env: {}, adapter: adapter, bin: dir)
      out, st = Open3.capture2("/bin/sh", "-c", adapter.launches.first[:command])
      assert st.success?
      assert_equal "<run>\n<fix>\n<--input>\n<pr=123>\n<--input>\n<who=it's me>\n<address the review>\n", out
    end
  end

  def test_an_adapter_that_cannot_bind_gives_the_shell_command_and_launches_nothing
    adapter = fake
    adapter.define_singleton_method(:name) { "herdr" }
    adapter.define_singleton_method(:bind!) { raise Wf::Adapter::Error, "herdr: no server is running (start herdr first)" }
    r = Wf::Tui::StartRun.call(workflow: "fix", request: "do it", cwd: "/my repo", env: {}, adapter: adapter,
                               bin: "/opt/wf/exe")
    assert_kind_of Wf::Tui::StartRun::Rejected, r
    assert_equal "herdr is not running; start it in a shell:\n" \
                 "cd '/my repo' && '/opt/wf/exe/wf' run 'fix' 'do it'\n" \
                 "(herdr: no server is running (start herdr first))", r.message
    assert_empty adapter.launches
  end

  # Multiplexers 05 (D24): the rejection names the adapter's multiplexer,
  # not installed apart from not running; the command follows as before.
  def test_the_rejections_name_the_adapters_multiplexer
    adapter = fake
    adapter.define_singleton_method(:name) { "tmux" }
    adapter.define_singleton_method(:bind!) { raise Wf::Adapter::Missing, "tmux: not found" }
    r = Wf::Tui::StartRun.call(workflow: "fix", request: "do it", cwd: "/repo", env: {}, adapter: adapter, bin: "/w")
    assert_equal "tmux is not installed; start it in a shell:\ncd '/repo' && '/w/wf' run 'fix' 'do it'\n(tmux: not found)",
                 r.message
    r = Wf::Tui::StartRun.resume(run: "r-1", cwd: "/repo", env: {}, adapter: adapter, bin: "/w")
    assert_equal "tmux is not installed; start it in a shell:\ncd '/repo' && '/w/wf' resume 'r-1'\n(tmux: not found)",
                 r.message

    adapter.define_singleton_method(:bind!) { raise Wf::Adapter::Error, "tmux: no server" }
    r = Wf::Tui::StartRun.call(workflow: "fix", request: "do it", cwd: "/repo", env: {}, adapter: adapter, bin: "/w")
    assert r.message.start_with?("tmux is not running; start it in a shell:\ncd '/repo' && "), r.message
    r = Wf::Tui::StartRun.resume(run: "r-1", cwd: "/repo", env: {}, adapter: adapter, bin: "/w")
    assert r.message.start_with?("tmux is not running; start it in a shell:\ncd '/repo' && "), r.message
    assert_empty adapter.launches
  end

  # TMUX_TMPDIR moves tmux's default socket, so a launched run reaches the
  # caller's default server; the caller's own TMUX and TMUX_PANE never go
  # (D12, D18).
  def test_a_launched_run_gets_tmux_tmpdir_and_never_tmux
    adapter = fake
    env = { "PATH" => "/bin", "TMUX_TMPDIR" => "/srv/tmux", "TMUX" => "/tmp/t,1,0", "TMUX_PANE" => "%1" }
    Wf::Tui::StartRun.call(workflow: "fix", request: "x", cwd: "/repo", env: env, adapter: adapter, bin: "/w")
    assert_equal({ "PATH" => "/bin", "TMUX_TMPDIR" => "/srv/tmux" }, adapter.launches.first[:env])
  end

  # The loop

  class Recorder
    attr_reader :frames

    def initialize = @frames = []
    def size = [12, 100]
    def open = nil
    def close = nil
    def paint(lines) = @frames << lines.map(&:rstrip)
  end

  def test_the_loop_loads_the_workflows_and_starts_through_the_injected_start
    with_tmp do |dir|
      clock = Wf::FakeClock.new
      store = Wf::Store.new(File.join(dir, ".wf"), clock: clock)
      r, w = IO.pipe
      w.write("n\tFix it\x13")
      w.close
      started = []
      painter = Recorder.new
      Wf::Tui.run(store: store, owner_key_id: "k", input: Wf::Tui::Input.new(r), painter: painter, clock: clock,
                  workflows: -> { Wf::Tui::App::Workflows.new(names: %w[fix gated], error: nil) },
                  start: lambda { |wf, req|
                    started << [wf, req]
                    Wf::Tui::StartRun::Ok.new(workflow: wf, tab: "t9")
                  })
      assert_equal [%w[gated Fix\ it]], started
      assert(painter.frames.any? { |f| f.last == "started wf run gated in tab t9" })
    ensure
      r&.close
    end
  end

  # tui 04: y on a stale run resumes it in its own tab.

  def test_a_resume_launches_wf_resume_in_a_tab_with_the_label_and_the_cwd
    adapter = fake
    r = Wf::Tui::StartRun.resume(run: "r-3f2a", cwd: "/my repo", env: { "PATH" => "/bin", "WF_RUN" => "x" },
                                 adapter: adapter, bin: "/opt/wf/exe")
    assert_equal Wf::Tui::StartRun::ResumeOk.new(run: "r-3f2a", tab: "fake-tab-1"), r
    l = adapter.launches.first
    assert_equal "'/opt/wf/exe/wf' resume 'r-3f2a'", l[:command]
    assert_equal "wf resume r-3f2a", l[:label]
    assert_equal "/my repo", l[:cwd]
    assert_equal({ "PATH" => "/bin" }, l[:env])
  end

  # Agent env 02a: the run's tab carries the TUI's whitelisted variables, so
  # its agents get the TUI's, not whatever the mux keeps; wf's own win.
  def test_a_start_and_a_resume_carry_the_whitelisted_variables
    env = { "PATH" => "/bin", "CLAUDE_CONFIG_DIR" => "/cfg", "EXAMPLE_TOKEN" => "t", "WF_RUN" => "x", "OTHER" => "o" }
    adapter = fake
    Wf::Tui::StartRun.call(workflow: "fix", request: "go", cwd: "/repo", env: env, adapter: adapter, bin: "/w",
                           agent_env: %w[CLAUDE_CONFIG_DIR EXAMPLE_* WF_* PATH])
    Wf::Tui::StartRun.resume(run: "r-1", cwd: "/repo", env: env, adapter: adapter, bin: "/w")
    assert_equal({ "CLAUDE_CONFIG_DIR" => "/cfg", "EXAMPLE_TOKEN" => "t", "PATH" => "/bin" }, adapter.launches[0][:env])
    assert_equal({ "CLAUDE_CONFIG_DIR" => "/cfg", "PATH" => "/bin" }, adapter.launches[1][:env])
  end

  def test_a_resume_without_herdr_gives_the_shell_command
    adapter = fake
    adapter.define_singleton_method(:bind!) { raise Wf::Adapter::Error, "herdr: no server is running" }
    r = Wf::Tui::StartRun.resume(run: "r-3f2a", cwd: "/my repo", env: {}, adapter: adapter, bin: "/opt/wf/exe")
    assert_instance_of Wf::Tui::StartRun::Rejected, r
    assert_includes r.message, "cd '/my repo' && '/opt/wf/exe/wf' resume 'r-3f2a'"
    assert_empty adapter.launches
  end

  def test_a_resume_without_herdr_names_the_runs_root_in_the_shell_command
    adapter = fake
    adapter.define_singleton_method(:bind!) { raise Wf::Adapter::Error, "herdr: no server is running" }
    r = Wf::Tui::StartRun.resume(run: "r-3f2a", cwd: "/my repo", env: { "WF_STATE_DIR" => "/s/beta" }, adapter: adapter,
                                 bin: "/opt/wf/exe")
    assert_includes r.message, "cd '/my repo' && WF_STATE_DIR='/s/beta' '/opt/wf/exe/wf' resume 'r-3f2a'"
  end

  def stale_app
    stale = Wf::Views::Inbox::Entry.new(kind: :stale, run: "r-3", step: "build", last_event_at: (NOW - 240).iso8601)
    Wf::Tui::App.new(owner_key_id: "k", state_dir: "/s").update(Wf::Tui::App::Poll.new(entries: [stale], now: NOW))
  end

  def test_enter_on_a_stale_entry_asks_and_the_footer_says_what
    a = stale_app.update(:enter)
    assert_equal Wf::Tui::App::ConfirmResume.new(run: "r-3", step: "build", age: 240), a.confirm
    assert_equal ["resume r-3? (build, last event 4m ago)", "[y resume] [n cancel]"], frame(a).last(2)
  end

  def test_n_and_esc_cancel_and_other_keys_wait
    asked = stale_app.update(:enter)
    assert_nil asked.update("n").confirm
    assert_nil asked.update(:escape).confirm
    assert_nil asked.update("n").resume
    assert_equal asked.confirm, asked.update("x").confirm
    refute asked.update("q").quit?, "q answers nothing while the question is open"
  end

  def test_y_makes_the_resume_request_and_the_result_is_a_notice
    a = stale_app.update(:enter).update("y")
    assert_nil a.confirm
    assert_equal Wf::Tui::App::Resume.new(run: "r-3"), a.resume
    ok = a.update(Wf::Tui::App::Resumed.new(text: "resuming r-3 in tab w1:t3"))
    assert_nil ok.resume
    assert_equal "resuming r-3 in tab w1:t3", ok.notice
    assert_equal "resuming r-3 in tab w1:t3", frame(ok).last
  end

  def test_the_stale_entry_help_says_enter_resume
    assert_includes frame(stale_app).last, "enter resume"
    assert_operator Wf::Tui::Frame::STALE_HELP.length, :<=, 80
    assert_operator Wf::Tui::Frame::RUN_STALE_HELP.length, :<=, 80
  end

  def test_the_runs_list_and_the_run_view_resume_a_stale_run_too
    row = Wf::Views::Runs::Row.new(run: "r-3", workflow: "fix", state: :stale, step: "build", age: 600)
    a = stale_app.update("r").update(Wf::Tui::App::Poll.new(entries: [], now: NOW, runs: [row]))
    a = a.update(:down) if a.runs_selected.nil?
    assert_equal "r-3", a.update(:enter).confirm.run
    live = Wf::Views::Runs::Row.new(run: "r-4", workflow: "fix", state: :running, step: "build", age: 1)
    b = stale_app.update("r").update(Wf::Tui::App::Poll.new(entries: [], now: NOW, runs: [live]))
    assert_equal :run, b.update(:enter).mode

    header = Wf::Views::Run::Header.new(run: "r-3", workflow: "fix", state: :stale, step: "build", turns: 1)
    view = Wf::Views::Run::View.new(header: header, steps: [], sessions: [], anomalies: [], tail: [])
    inrun = stale_app.update("v").update(Wf::Tui::App::Poll.new(entries: [], now: NOW, view: view))
    assert_equal "r-3", inrun.update("r").confirm.run
    assert_includes frame(inrun).last, "r resume"
  end
end

