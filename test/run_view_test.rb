# frozen_string_literal: true

require "test_helper"
require "support/acceptance"

# Wf::Views::Run.build: one run's projection, step history and event tail.
class RunViewTest < Minitest::Test
  include WfTestHelpers

  AT7 = File.expand_path("../acceptance/007-owner-sends-it-back", __dir__)

  def at7
    Dir.mktmpdir("wf-run-view") do |tmp|
      at = AcceptanceRun.new(AT7, File.realpath(tmp)).call
      yield at, Wf::Views::Run.build(at.store, run: AcceptanceRun::RUN, now: Time.utc(2026, 11, 16, 22, 1, 0))
    end
  end

  def test_at7_step_rows_tell_the_bounce_and_the_owners_two_answers
    at7 do |_, view|
      assert_equal [
        %w[build dev start done 3],
        %w[review reviewer done done 3],
        ["approve", "human owner", "done", "changes", "3"],
        %w[build dev changes done 3],
        %w[review reviewer done done 3],
        ["approve", "human owner", "done", "approve", "1"],
        ["done", nil, "approve", nil, "0"]
      ], view.steps.map { |r| [r.step, r.by, r.trigger, r.outcome, r.duration.to_s] }
      assert_equal [false, false, true, false, false, true, false], view.steps.map(&:human)
    end
  end

  def test_step_refs_are_the_accepted_results
    at7 do |at, view|
      texts = view.steps.map { |r| r.ref && at.store.blob(r.ref) }
      assert_equal ["Added the button.", "Looks fine.", "Rename copyBtn to copyButton.", "Renamed copyBtn.",
                    "Looks fine.", "Ship it.", nil], texts
    end
  end

  def test_header_sessions_and_tail
    at7 do |at, view|
      h = view.header
      assert_equal ["r-0001", "fix", :done, "done", 6, nil], [h.run, h.workflow, h.state, h.step, h.turns, h.blocked_reason]
      assert_equal({ "dev" => ["herdr", "fake-tab-1", "fake-pane-1", "idle"],
                     "reviewer" => ["herdr", "fake-tab-2", "fake-pane-2", "idle"] },
                   view.sessions.to_h { |s| [s.role, [s.mux, s.window, s.pane, s.status]] })
      assert_equal [], view.anomalies
      assert_equal (22..41).to_a, view.tail.map(&:seq)
      last = view.tail.last
      assert_equal ["run.ended", "runner", 44, "cause=done rc=0"], [last.type, last.author, last.age, last.summary]
      reported = view.tail.find { |e| e.seq == 38 }
      ref = at.events[37]["payload"]["text_ref"]
      assert_equal "step=approve exit=approve text_ref=#{ref[0, 12]}", reported.summary
    end
  end

  # Hand-written logs for the states AT-7 does not reach.
  def with_store
    Dir.mktmpdir("wf-run-view") do |tmp|
      clock = Wf::FakeClock.new
      store = Wf::Store.new(File.join(File.realpath(tmp), ".wf"), clock: clock)
      yield store, clock
    end
  end

  def running(store, run)
    a = ->(type, payload) { store.append(run, type: type, author: "runner", payload: payload) }
    a.("workflow.bound", { "workflow" => "fix", "digest" => "d" })
    a.("run.started", { "cause" => "start" })
    a.("worktree.created", { "path" => "/w/#{run}", "branch" => "wf/#{run}", "base" => "main", "head" => "a" * 40 })
    a.("script.pinned", { "script" => "tests", "files" => [{ "path" => "bin/test", "sha256" => "b" * 64 }] })
    a.("step.entered", { "from" => nil, "to" => "verify", "trigger" => "start", "script" => true })
    a.("script.started", { "step" => "verify", "command" => "bin/test", "pins" => [{ "path" => "bin/test", "sha256" => "b" * 64 }] })
  end

  def test_a_running_run_without_a_live_runner_is_stale
    with_store do |store, clock|
      running(store, "r-1")
      clock.sleep(90)
      view = Wf::Views::Run.build(store, run: "r-1", now: clock.now)
      assert_equal :stale, view.header.state
      row = view.steps.last
      assert_equal ["verify", "script tests", "open", 90], [row.step, row.by, row.outcome, row.duration]
      assert_equal({ path: "/w/r-1", branch: "wf/r-1", base: "main", head: "a" * 40 }, view.header.worktree)
    end
  end

  # Logs from before step.entered marked script steps still name the script.
  def test_a_script_step_without_the_marker_is_named_by_its_script_started
    with_store do |store, clock|
      store.append("r-1", type: "workflow.bound", author: "runner", payload: { "workflow" => "fix" })
      store.append("r-1", type: "run.started", author: "runner", payload: {})
      store.append("r-1", type: "step.entered", author: "runner", payload: { "to" => "verify", "trigger" => "start" })
      store.append("r-1", type: "script.started", author: "runner", payload: { "step" => "verify", "command" => "bin/test" })
      assert_equal "script bin/test", Wf::Views::Run.build(store, run: "r-1", now: clock.now).steps.last.by
    end
  end

  def test_a_running_run_under_the_lock_is_running
    with_store do |store, clock|
      running(store, "r-1")
      view = store.hold_run("r-1") { Wf::Views::Run.build(store, run: "r-1", now: clock.now) }
      assert_equal :running, view.header.state
    end
  end

  def test_a_running_run_the_lock_does_not_name_is_stale
    with_store do |store, clock|
      running(store, "r-1")
      view = store.hold_run("r-2") { Wf::Views::Run.build(store, run: "r-1", now: clock.now) }
      assert_equal :stale, view.header.state
    end
  end

  def test_a_blocked_run_shows_its_reason_and_the_last_steps_exit
    with_store do |store, clock|
      running(store, "r-1")
      store.append("r-1", type: "step.reported", author: "runner",
                          payload: { "step" => "verify", "exit" => "failed", "text_ref" => store.put_blob("1 failure") })
      store.append("r-1", type: "run.ended", author: "runner", payload: { "cause" => "blocked", "reason" => "exit_failed" })
      view = Wf::Views::Run.build(store, run: "r-1", now: clock.now)
      assert_equal [:blocked, "exit_failed"], [view.header.state, view.header.blocked_reason]
      assert_equal ["failed", "1 failure"], [view.steps.last.outcome, store.blob(view.steps.last.ref)]
    end
  end

  def test_a_halted_run_shows_the_halt_message_in_the_header
    with_store do |store, clock|
      running(store, "r-1")
      store.append("r-1", type: "run.ended", author: "runner",
                          payload: { "cause" => "blocked", "reason" => "halted", "message" => "3 rounds; over to you" })
      view = Wf::Views::Run.build(store, run: "r-1", now: clock.now)
      assert_equal ["halted", "3 rounds; over to you"], [view.header.blocked_reason, view.header.halt_message]
      assert_includes Wf::Views::Run.header_lines(view.header), "blocked:  halted: 3 rounds; over to you"
    end
  end

  def test_a_run_stopped_by_the_step_cap_shows_its_message_in_the_header
    with_store do |store, clock|
      running(store, "r-1")
      store.append("r-1", type: "run.ended", author: "runner",
                          payload: { "cause" => "blocked", "reason" => "step_limit", "message" => "step build would be entered a 6th time" })
      view = Wf::Views::Run.build(store, run: "r-1", now: clock.now)
      assert_includes Wf::Views::Run.header_lines(view.header), "blocked:  step_limit: step build would be entered a 6th time"
    end
  end

  def test_a_resumed_run_says_how_many_times_in_the_header
    with_store do |store, clock|
      running(store, "r-1")
      view = Wf::Views::Run.build(store, run: "r-1", now: clock.now)
      assert_nil view.header.resumed
      refute(Wf::Views::Run.header_lines(view.header).any? { |l| l.include?("resumed") })
      2.times { store.append("r-1", type: "run.started", author: "runner", payload: { "cause" => "resume" }) }
      view = Wf::Views::Run.build(store, run: "r-1", now: clock.now)
      assert_equal 2, view.header.resumed
      assert_includes Wf::Views::Run.header_lines(view.header), "resumed:  2×"
    end
  end

  # Cycle detach 05: a terminal's runner (pid 100) hands the run over.
  def detach(store, run, via: "command")
    store.append(run, type: "run.detached", author: "runner",
                      payload: { "by" => "owner", "via" => via, "step" => "verify", "waiting" => nil })
  end

  def resume(store, run, pid)
    store.append(run, type: "run.started", author: "runner", payload: { "cause" => "resume", "pid" => pid })
  end

  def detached_lines(store, run, now)
    Wf::Views::Run.header_lines(Wf::Views::Run.build(store, run: run, now: now).header)
  end

  def test_a_run_detached_to_the_daemon_says_when_and_how_and_is_not_resumed
    with_store do |store, clock|
      running(store, "r-1")
      store.append("r-1", type: "run.started", author: "runner", payload: { "cause" => "start", "pid" => 100 })
      detach(store, "r-1")
      resume(store, "r-1", 200)
      view = Wf::Views::Run.build(store, run: "r-1", now: clock.now)
      assert_nil view.header.resumed
      in_utc do
        lines = Wf::Views::Run.header_lines(view.header)
        assert_includes lines, "detached: 2026-11-16 22:00 to the daemon (via wf detach)"
        refute(lines.any? { |l| l.start_with?("resumed") })
      end
    end
  end

  def test_a_run_detached_with_the_key_names_ctrl_backslash
    with_store do |store, clock|
      running(store, "r-1")
      store.append("r-1", type: "run.started", author: "runner", payload: { "cause" => "start", "pid" => 100 })
      detach(store, "r-1", via: "key")
      resume(store, "r-1", 200)
      in_utc do
        assert_includes detached_lines(store, "r-1", clock.now), "detached: 2026-11-16 22:00 to the daemon (via Ctrl-\\)"
      end
    end
  end

  def test_a_crash_resume_still_counts_beside_a_detach
    with_store do |store, clock|
      running(store, "r-1")
      store.append("r-1", type: "run.started", author: "runner", payload: { "cause" => "start", "pid" => 100 })
      resume(store, "r-1", 150)
      detach(store, "r-1")
      resume(store, "r-1", 200)
      in_utc do
        lines = detached_lines(store, "r-1", clock.now)
        assert_includes lines, "resumed:  1×"
        assert_includes lines, "detached: 2026-11-16 22:00 to the daemon (via wf detach)"
      end
    end
  end

  # Another wf resume, in a terminal, took the run in the handover's window
  # (run.started's holder): nothing moved to the daemon.
  def test_a_detach_another_terminal_took_is_a_resume_and_no_move
    with_store do |store, clock|
      running(store, "r-1")
      store.append("r-1", type: "run.started", author: "runner", payload: { "cause" => "start", "pid" => 100 })
      detach(store, "r-1")
      store.append("r-1", type: "run.started", author: "runner",
                          payload: { "cause" => "resume", "pid" => 200, "holder" => "terminal" })
      lines = detached_lines(store, "r-1", clock.now)
      refute(lines.any? { |l| l.start_with?("detached") })
      assert_includes lines, "resumed:  1×"
    end
  end

  def test_a_detach_the_runner_kept_shows_no_move_and_no_resume
    with_store do |store, clock|
      running(store, "r-1")
      store.append("r-1", type: "run.started", author: "runner", payload: { "cause" => "start", "pid" => 100 })
      detach(store, "r-1")
      resume(store, "r-1", 100)
      lines = detached_lines(store, "r-1", clock.now)
      refute(lines.any? { |l| l.start_with?("detached") || l.start_with?("resumed") })
    end
  end

  # Cycle trust-and-step-hooks 03: beside the exit, while the step's answer is
  # being taken and once it is left; an agent's own via counts for nothing.
  def test_a_step_answered_through_a_hook_says_so
    with_store do |store, clock|
      a = ->(type, payload, author = "runner") { store.append("r-1", type: type, author: author, payload: payload) }
      via = { "hook" => "github", "author" => "octocat", "url" => nil }
      key = Wf::OwnerKey.init!(File.join(store.root, "owner"))
      a.("workflow.bound", { "workflow" => "fix", "digest" => "d" })
      a.("run.started", { "cause" => "start" })
      a.("principal.bound", { "role" => "owner", "key_id" => key.key_id, "public_key" => key.public_key })
      a.("step.entered", { "from" => nil, "to" => "build", "trigger" => "start" })
      a.("turn.started", { "role" => "dev", "turn" => 1 })
      built = a.("step.reported", { "step" => "build", "exit" => "done", "text_ref" => store.put_blob("Built."), "via" => via }, "agent:r-1/dev")
      a.("step.entered", { "from" => "build", "to" => "approve", "trigger" => "done", "cause_ref" => built["id"], "exits" => %w[approve changes] })
      opened = a.("turn.started", { "role" => "owner", "turn" => 1 })
      rows = -> { Wf::Views::Run.step_rows(Wf::Views::Run.build(store, run: "r-1", now: clock.now).steps) }

      answered = store.hold_run("r-1") do
        Wf::Actions::Answer.call(store: store, run: "r-1", exit: "approve", text: "ok", key: key, via: via, turn: opened["id"]).event
      end
      assert_match(/approve +human owner +done +approve  via github \(octocat\)  0s/, rows.call.last)
      refute_includes rows.call.first, "via"

      a.("turn.ended", { "role" => "owner", "turn" => 1, "outcome" => "reported" })
      a.("step.entered", { "from" => "approve", "to" => "done", "trigger" => "approve", "cause_ref" => answered["id"] })
      assert_match(/approve +human owner +done +approve  via github \(octocat\)  0s/, rows.call[1])
      assert_equal [false, true, false], rows.call.map { |r| r.include?("via") }
      assert_includes Wf::Views::Run.render(Wf::Views::Run.build(store, run: "r-1", now: clock.now)), rows.call[1].rstrip
    end
  end

  def test_anomalies_are_listed
    with_store do |store, clock|
      running(store, "r-1")
      store.append("r-1", type: "step.reported", author: "agent:r-1/dev", payload: { "step" => "verify", "exit" => "done" })
      view = Wf::Views::Run.build(store, run: "r-1", now: clock.now)
      assert_equal [6 + 1], view.anomalies.map { |a| a[:seq] }
    end
  end

  def test_the_tail_is_the_last_20_events
    with_store do |store, clock|
      running(store, "r-1")
      30.times { |i| store.append("r-1", type: "agent.signaled", author: "runner", payload: { "role" => "dev", "signal" => i.even? ? "busy" : "idle" }) }
      view = Wf::Views::Run.build(store, run: "r-1", now: clock.now)
      assert_equal (17..36).to_a, view.tail.map(&:seq)
    end
  end
  # Cycle daemon 02: a paused run (D4), from a hand-written log.
  def pause(store, run, waiting: nil)
    store.append(run, type: "run.paused", author: "runner",
                      payload: { "by" => "owner", "why" => "maintenance", "stop" => "s-1a2b", "waiting" => waiting })
  end

  def test_a_paused_run_says_when_and_why_in_the_header_and_is_not_stale
    with_store do |store, clock|
      running(store, "r-1")
      pause(store, "r-1")
      view = Wf::Views::Run.build(store, run: "r-1", now: clock.now)
      assert_equal :paused, view.header.state
      assert_equal "open", view.steps.last.outcome
      in_utc do
        assert_includes Wf::Views::Run.header_lines(view.header),
                        "state:    paused 2026-11-16 22:00 by the owner (maintenance)"
      end
    end
  end

  def test_a_run_the_daemon_did_not_resume_says_why_under_the_header
    with_store do |store, clock|
      running(store, "r-1")
      store.append("r-1", type: "run.not_resumed", author: "runner",
                          payload: { "by" => "daemon", "cause" => "recover", "reason" => "herdr is not running" })
      lines = Wf::Views::Run.header_lines(Wf::Views::Run.build(store, run: "r-1", now: clock.now).header)
      assert_includes lines, "state:    stale (no runner holds this run)"
      assert_includes lines, "not resumed: herdr is not running"
    end
  end

  # The event tail, where run.started already shows, tells who resumed or
  # recovered the run and when.
  def test_resumed_and_recovered_show_in_the_event_tail
    with_store do |store, clock|
      running(store, "r-1")
      pause(store, "r-1")
      store.append("r-1", type: "run.resumed", author: "runner", payload: { "by" => "owner", "paused_seq" => 7 })
      store.append("r-1", type: "run.started", author: "runner", payload: { "cause" => "resume" })
      store.append("r-1", type: "run.recovered", author: "runner",
                          payload: { "by" => "daemon", "step" => "verify", "kind" => "script", "rerun" => true,
                                     "last_event_at" => clock.now.utc.iso8601 })
      view = Wf::Views::Run.build(store, run: "r-1", now: clock.now)
      assert_equal [], view.anomalies
      assert_equal [%w[run.resumed by=owner], %w[run.recovered by=daemon]],
                   view.tail.select { |e| %w[run.resumed run.recovered].include?(e.type) }
                       .map { |e| [e.type, e.summary.split.first] }
    end
  end

  # held: the [root, run] pairs the daemon holds (Views.in_terminal?).
  def test_a_live_run_the_daemon_does_not_hold_is_in_a_terminal
    with_store do |store, clock|
      running(store, "r-1")
      view = ->(held) { store.hold_run("r-1") { Wf::Views::Run.build(store, run: "r-1", now: clock.now, held: held) } }
      assert_equal "state:    running  [in a terminal]", Wf::Views::Run.header_lines(view.call(Set.new).header)[1]
      assert_equal "state:    running", Wf::Views::Run.header_lines(view.call(Set[[store.root, "r-1"]]).header)[1]
      assert_equal "state:    running", Wf::Views::Run.header_lines(view.call(nil).header)[1]
    end
  end

  def test_a_stale_run_is_never_in_a_terminal
    with_store do |store, clock|
      running(store, "r-1")
      view = Wf::Views::Run.build(store, run: "r-1", now: clock.now, held: Set.new)
      assert_equal [:stale, false], [view.header.state, view.header.terminal]
    end
  end
end
