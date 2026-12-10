# frozen_string_literal: true

require "test_helper"

# `wf show [run]` and `wf show <run> <ref>`.
class ShowCLITest < Minitest::Test
  def setup
    @tmp = File.realpath(Dir.mktmpdir("wf-show-cli"))
    @env = { "WF_STATE_DIR" => File.join(@tmp, ".wf"), "XDG_STATE_HOME" => File.join(@tmp, "state") }
    @clock = Wf::FakeClock.new
    @store = Wf::Store.new(@env["WF_STATE_DIR"], clock: @clock)
  end

  def teardown = FileUtils.rm_rf(@tmp)

  def append(run, type, payload, author: "runner") = @store.append(run, type: type, author: author, payload: payload)

  def show(*args)
    out = StringIO.new
    err = StringIO.new
    code = Wf::CLI.start(["show", *args], env: @env, cwd: @tmp, out: out, err: err, clock: @clock)
    [code, out.string, err.string]
  end

  def a_run(run = "r-1")
    append(run, "workflow.bound", { "workflow" => "fix", "digest" => "d", "mux" => { "kind" => "tmux", "socket" => nil } })
    append(run, "run.started", { "cause" => "start", "request_ref" => @store.put_blob("add a button") })
    append(run, "step.entered", { "from" => nil, "to" => "build", "trigger" => "start", "cause_ref" => "#{run}:1" })
    append(run, "session.opened", { "role" => "dev", "mux" => "tmux", "window_id" => "@3", "pane_id" => "%7" })
    append(run, "turn.started", { "role" => "dev", "turn" => 1, "prompt_ref" => @store.put_blob("Build it.") })
    @clock.sleep(65)
    @text_ref = @store.put_blob("Added the button.\nAnd a test.\n")
    append(run, "step.reported", { "step" => "build", "exit" => "done", "text_ref" => @text_ref }, author: "agent:#{run}/dev")
    append(run, "turn.ended", { "role" => "dev", "turn" => 1, "outcome" => "reported" })
    append(run, "step.entered", { "from" => "build", "to" => "done", "trigger" => "done", "cause_ref" => "#{run}:6" })
    append(run, "run.ended", { "cause" => "done", "rc" => 0 })
    @clock.sleep(120)
  end

  def test_the_sections_in_order
    a_run
    code, out, = show("r-1")
    assert_equal 0, code
    assert_equal <<~TEXT, out
      run:      r-1 (workflow fix)
      state:    done
      step:     done
      turns:    1

      steps
        build  dev  start  done  1m  #{@text_ref[0, 12]}
        done   -    done   -     0s  -

      sessions
        dev  tmux  window @3  pane %7  -

      events (last 9)
        #1  3m  workflow.bound  runner         workflow=fix digest=d mux={"kind":"tmux","socket":null}
        #2  3m  run.started     runner         cause=start request_ref=#{@store.put_blob("add a button")[0, 12]}
        #3  3m  step.entered    runner         to=build trigger=start cause_ref=r-1:1
        #4  3m  session.opened  runner         role=dev mux=tmux window_id=@3 pane_id=%7
        #5  3m  turn.started    runner         role=dev turn=1 prompt_ref=#{@store.put_blob("Build it.")[0, 12]}
        #6  2m  step.reported   agent:r-1/dev  step=build exit=done text_ref=#{@text_ref[0, 12]}
        #7  2m  turn.ended      runner         role=dev turn=1 outcome=reported
        #8  2m  step.entered    runner         from=build to=done trigger=done cause_ref=r-1:6
        #9  2m  run.ended       runner         cause=done rc=0
    TEXT
  end

  def test_a_dismissed_run_says_when_and_why
    append("r-1", "workflow.bound", { "workflow" => "fix", "digest" => "d" })
    append("r-1", "run.started", { "cause" => "start" })
    key = Wf::OwnerKey.init!(Wf::OwnerKey.dir(@env))
    append("r-1", "principal.bound", { "role" => "owner", "key_id" => key.key_id, "public_key" => key.public_key })
    append("r-1", "run.ended", { "cause" => "blocked", "reason" => "script_failed", "rc" => 1 })
    assert_equal 0, Wf::CLI.start(["dismiss", "r-1", "delivered by hand at 6f05b99\nmore"], env: @env, cwd: @tmp,
                                                                                            out: StringIO.new, err: StringIO.new, clock: @clock)
    @clock.sleep(180)
    out = show("r-1")[1]
    assert_includes out, "blocked:  script_failed\ndismissed: #5 3m ago  delivered by hand at 6f05b99\n"
  end

  def test_the_latest_run_when_none_is_given
    a_run("r-1")
    a_run("r-2")
    assert_match(/\Arun:      r-2 /, show[1])
  end

  def test_anomalies_get_their_own_section
    a_run
    append("r-1", "step.reported", { "step" => "build", "exit" => "done" }, author: "agent:r-1/dev")
    out = show("r-1")[1]
    assert_match(/\n\nanomalies\n  #10 step.reported by agent:r-1\/dev: .+\n\nevents/, out)
  end

  def test_a_blob_by_its_full_ref
    a_run
    assert_equal [0, "Added the button.\nAnd a test.\n", ""], show("r-1", @text_ref)
  end

  def test_a_blob_by_a_unique_prefix
    a_run
    assert_equal [0, "Added the button.\nAnd a test.\n", ""], show("r-1", @text_ref[0, 8])
  end

  def test_a_prefix_shorter_than_8_is_refused
    a_run
    code, out, err = show("r-1", @text_ref[0, 7])
    assert_equal [1, ""], [code, out]
    assert_match(/at least 8/, err)
  end

  def test_an_unknown_prefix_is_refused
    a_run
    code, _, err = show("r-1", "ffffffff")
    assert_equal 1, code
    assert_match(/no ref ffffffff in run r-1/, err)
  end

  def test_an_ambiguous_prefix_is_refused
    a_run
    append("r-1", "script.ended", { "step" => "x", "stdout_ref" => "abcdef12#{"0" * 56}" })
    append("r-1", "script.ended", { "step" => "x", "stdout_ref" => "abcdef12#{"1" * 56}" })
    code, _, err = show("r-1", "abcdef12")
    assert_equal 1, code
    assert_match(/abcdef12 is ambiguous in run r-1/, err)
  end

  def test_an_unknown_run_is_refused
    assert_equal 1, show("r-nope")[0]
  end

  def status(*args)
    out = StringIO.new
    Wf::CLI.start(["status", *args], env: @env, cwd: @tmp, out: out, err: StringIO.new, clock: @clock)
    out.string
  end

  # Cycle multiplexers 02 (D24): sessions in neutral words, naming the mux.
  def test_status_names_the_runs_mux_window_and_pane
    a_run
    assert_includes status("r-1"), "session:  dev tmux window @3 pane %7 status -\n"
  end

  # A log from before the cycle records no mux: it is herdr, its tabs windows.
  def test_an_old_log_shows_its_sessions_in_neutral_words
    FileUtils.rm_rf(@env["WF_STATE_DIR"])
    FileUtils.cp_r(WfTestHelpers::OLD_HERDR_LOG, @env["WF_STATE_DIR"])
    assert_includes status("r-old-done"), "session:  dev herdr window fake-tab-1 pane fake-pane-1 status idle\n"
    assert_includes show("r-old-done")[1], <<~TEXT
      sessions
        dev       herdr  window fake-tab-1  pane fake-pane-1  idle
        reviewer  herdr  window fake-tab-2  pane fake-pane-2  idle
    TEXT
  end

  def test_status_and_show_print_a_halt_message_with_the_reason
    append("r-1", "workflow.bound", { "workflow" => "fix", "digest" => "d" })
    append("r-1", "run.started", { "cause" => "start" })
    append("r-1", "run.ended", { "cause" => "blocked", "reason" => "halted", "message" => "over to the owner", "rc" => 1 })
    assert_includes show("r-1")[1], "blocked:  halted: over to the owner\n"
    out = StringIO.new
    Wf::CLI.start(["status", "r-1"], env: @env, cwd: @tmp, out: out, err: StringIO.new, clock: @clock)
    assert_includes out.string, "blocked:  halted: over to the owner\n"
  end
end
