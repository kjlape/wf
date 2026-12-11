# frozen_string_literal: true

require "test_helper"

class ProjectionTest < Minitest::Test
  include WfTestHelpers

  def setup
    @seq = 0
  end

  def ev(type, payload = {}, author: "runner", **rest)
    payload = payload.merge(rest.transform_keys(&:to_s))
    @seq += 1
    { "seq" => @seq, "id" => "r-1:#{@seq}", "run" => "r-1", "type" => type, "author" => author, "payload" => payload }
  end

  def started
    [ev("workflow.bound", "workflow" => "fix", "digest" => "d"), ev("run.started", "cause" => "start"),
     ev("step.entered", "from" => nil, "to" => "build", "trigger" => "start", "turn" => 0),
     ev("session.opened", "role" => "dev", "tab_id" => "t", "pane_id" => "p"),
     ev("agent.signaled", "role" => "dev", "signal" => "idle"),
     ev("turn.started", "role" => "dev", "turn" => 1)]
  end

  # Cycle multiplexers 02 (D15): a log from before the cycle names a tab and
  # no mux; a new one names a window and records its mux.
  def neutral(mux: { "kind" => "tmux", "socket" => nil })
    [ev("workflow.bound", "workflow" => "fix", "digest" => "d", "mux" => mux), ev("run.started", "cause" => "start"),
     ev("step.entered", "from" => nil, "to" => "build", "trigger" => "start", "turn" => 0),
     ev("session.opened", "role" => "dev", "mux" => mux["kind"], "window_id" => "t", "pane_id" => "p"),
     ev("agent.signaled", "role" => "dev", "signal" => "idle"),
     ev("turn.started", "role" => "dev", "turn" => 1)]
  end

  def report(exit_name = "done", step: "build", author: "agent:r-1/dev")
    ev("step.reported", { "step" => step, "exit" => exit_name, "text_ref" => "abc" }, author: author)
  end

  def fold(events) = Wf::Projection.fold(events)

  def test_entered_counts_runner_step_entered_per_step_and_ignores_agent_authored_ones
    events = started + [ev("step.entered", { "from" => "build", "to" => "build" }, author: "agent:r-1/dev"),
                        ev("step.entered", "from" => "build", "to" => "review", "trigger" => "done"),
                        ev("step.entered", "from" => "review", "to" => "build", "trigger" => "done")]
    s = fold(events)
    assert_equal({ "build" => 2, "review" => 1 }, s.entered)
    refute s.to_h.key?(:entered), "to_h is unchanged"
    assert_equal({}, fold([]).entered)
  end

  def test_agent_authored_step_entered_is_inert_and_flagged
    events = started + [ev("step.entered", { "from" => "build", "to" => "done" }, author: "agent:r-1/dev"),
                        ev("run.ended", { "cause" => "done", "rc" => 0 }, author: "agent:r-1/dev")]
    s = fold(events)
    assert_equal :running, s.state
    assert_equal "build", s.step
    assert_equal [7, 8], s.anomalies.map { |a| a[:seq] }
  end

  def test_accepted_report_sets_result_but_not_step
    s = fold(started + [report])
    assert_equal "abc", s.result
    assert_equal "build", s.step
    assert_equal :running, s.state
    assert_empty s.anomalies
  end

  def test_report_from_the_wrong_role_is_rejected
    s = fold(started + [report(author: "agent:r-1/reviewer")])
    assert_nil s.result
    assert_match(/does not perform/, s.anomalies.first[:reason])
  end

  def test_report_for_another_step_is_rejected
    s = fold(started + [report(step: "verify")])
    assert_nil s.result
    assert_match(/not accepting/, s.anomalies.first[:reason])
  end

  def test_second_report_in_a_turn_is_rejected
    s = fold(started + [report, report("blocked")])
    assert_equal "done", s.report["exit"]
    assert_match(/already accepted/, s.anomalies.first[:reason])
  end

  def test_report_outside_an_open_turn_is_rejected
    events = started + [ev("turn.ended", "role" => "dev", "turn" => 1, "outcome" => "no_result"), report]
    assert_match(/no turn is open/, fold(events).anomalies.first[:reason])
  end

  def test_runner_events_drive_state
    events = started + [report, ev("agent.signaled", "role" => "dev", "signal" => "busy"),
                        ev("turn.ended", "turn" => 1, "outcome" => "reported"),
                        ev("step.entered", "from" => "build", "to" => "done", "trigger" => "done"),
                        ev("run.ended", "cause" => "done", "rc" => 0)]
    h = fold(events).to_h
    assert_equal({ state: :done, step: "done", turns: 1, result: "abc", blocked_reason: nil,
                   sessions: { "dev" => { window_id: "t", pane_id: "p", status: "busy" } }, anomalies: [] }, h)
  end

  def test_old_and_new_session_fields_project_the_same_rows
    assert_equal fold(started).sessions, fold(neutral).sessions
    assert_equal({ "dev" => { window_id: "t", pane_id: "p", status: "idle" } }, fold(started).sessions)
  end

  def test_the_recorded_mux_is_projected_and_an_old_log_has_none
    assert_equal({ kind: "tmux", socket: "work" }, fold(neutral(mux: { "kind" => "tmux", "socket" => "work" })).mux)
    assert_equal({ kind: "herdr", socket: nil }, fold(neutral(mux: { "kind" => "herdr" })).mux)
    assert_equal({ kind: "tmux", socket: nil }, fold(neutral).to_h[:mux])
    assert_nil fold(started).mux
    refute fold(started).to_h.key?(:mux), "an old log's to_h is unchanged"
  end

  def test_the_group_is_read_from_old_and_new_group_opened
    group = ->(payload) { fold(started + [ev("group.opened", payload)]).group }
    assert_equal "g-1", group.({ "group_id" => "g-1", "path" => "/w", "label" => "r-1" })
    assert_equal "g-1", group.({ "mux" => "tmux", "group_id" => "g-1", "path" => "/w", "label" => "r-1" })
  end

  # Who performs a step and which exits it offers come from the log alone:
  # the open turn's role and step.entered.exits.
  def test_role_and_exits_come_from_the_log
    events = [ev("workflow.bound", "workflow" => "fix", "digest" => "d"), ev("run.started", "cause" => "start"),
              ev("step.entered", "from" => nil, "to" => "judge", "trigger" => "start", "turn" => 0,
                                 "exits" => %w[approve changes blocked]),
              ev("turn.started", "role" => "reviewer", "turn" => 1)]
    s = fold(events + [report("done", step: "judge", author: "agent:r-1/reviewer")])
    assert_match(/exit "done" is not allowed in step "judge"/, s.anomalies.first[:reason])
    s = fold(events + [report("approve", step: "judge", author: "agent:r-1/dev")])
    assert_match(/role dev does not perform step "judge" \(reviewer does\)/, s.anomalies.first[:reason])
    s = fold(events + [report("approve", step: "judge", author: "agent:r-1/reviewer")])
    assert_equal "approve", s.report["exit"]
    assert_equal %w[approve changes blocked], s.exits
  end

  def test_exits_default_to_done_and_blocked
    assert_equal %w[done blocked], fold(started).exits
  end

  def test_blocked_reason
    s = fold(started + [ev("run.ended", "cause" => "blocked", "reason" => "no_result", "rc" => 1)])
    assert_equal [:blocked, "no_result"], [s.state, s.blocked_reason]
  end

  def test_fold_is_pure
    events = started.freeze
    a = fold(events).to_h
    b = fold(events).to_h
    assert_equal a, b
  end
  def test_completed_lists_steps_left_on_an_accepted_report_only
    s = fold(started + [report("maybe"), ev("turn.ended", "role" => "dev", "turn" => 1)])
    assert_empty s.completed, "a rejected report completes nothing"
    events = started
    accepted = report
    s = fold(events + [accepted, ev("turn.ended", "role" => "dev", "turn" => 1),
                        ev("step.entered", "from" => "build", "to" => "done", "trigger" => "done", "turn" => 1)])
    assert_equal [{ "step" => "build", "exit" => "done", "text_ref" => "abc", "id" => accepted["id"],
                    "seq" => accepted["seq"], "role" => "dev" }], s.completed
    refute s.to_h.key?(:completed), "completed is bookkeeping, not part of the public shape"
  end

  # Runner events are unsigned, so a direct append can write one. A runner
  # step.reported is a script step's result, and a script step opens no turn;
  # one that arrives while a turn is open is not the runner's.
  def test_runner_report_while_a_turn_is_open_is_rejected
    s = fold(started + [report(author: "runner")])
    assert_nil s.report
    assert_equal ["step.reported"], s.anomalies.map { |a| a[:type] }
  end

  def test_runner_report_does_not_answer_a_human_step
    events = [ev("workflow.bound", "workflow" => "fix", "digest" => "d"), ev("run.started", "cause" => "start"),
              ev("principal.bound", "role" => "owner", "key_id" => "k1", "public_key" => "pk"),
              ev("step.entered", "from" => nil, "to" => "approve", "trigger" => "start", "turn" => 0),
              ev("turn.started", "role" => "owner", "turn" => 1),
              report("done", step: "approve", author: "runner")]
    s = fold(events)
    assert_nil s.report
    assert_nil s.result
  end

  def test_runner_report_in_a_script_step_is_its_result
    events = started.first(2) +
             [ev("step.entered", "from" => nil, "to" => "build", "trigger" => "start", "turn" => 0, "script" => true),
              report(author: "runner")]
    assert_equal "done", fold(events).report["exit"]
  end

  # The gaps with no turn open inside an agent step: before the first
  # turn.started, and between a no_result turn.ended and the retry.
  def test_runner_report_in_an_agent_step_with_no_turn_open_is_rejected
    before_turn = fold(started.first(3) + [report(author: "runner")])
    assert_nil before_turn.report
    assert_equal ["step.reported"], before_turn.anomalies.map { |a| a[:type] }

    between = fold(started + [ev("turn.ended", "role" => "dev", "turn" => 1, "outcome" => "no_result"),
                              report(author: "runner")])
    assert_nil between.report
  end

  # Logs recorded before step.entered marked script steps (r-777d, r-81ff):
  # the verify step is unmarked, and its script.started is what shows the
  # runner ran a script there.
  def unmarked_verify
    events = started + [report, ev("turn.ended", "role" => "dev", "turn" => 1, "outcome" => "reported"),
                        ev("step.entered", "from" => "build", "to" => "verify", "trigger" => "done", "turn" => 1)]
    [events, ev("script.started", "step" => "verify", "command" => "bin/test"),
     ev("script.ended", "step" => "verify", "rc" => 0), report(step: "verify", author: "runner")]
  end

  def test_runner_report_in_an_unmarked_step_after_its_script_started_is_its_result
    head, started_script, ended, runner_report = unmarked_verify
    s = fold(head + [started_script, ended, runner_report,
                     ev("step.entered", "from" => "verify", "to" => "review", "trigger" => "done", "turn" => 0)])
    assert_empty s.anomalies
    assert_equal %w[build verify], s.completed.map { |c| c["step"] }
  end

  def test_runner_report_in_an_unmarked_step_without_a_script_started_is_rejected
    head, _started_script, ended, runner_report = unmarked_verify
    s = fold(head + [ended, runner_report])
    assert_nil s.report
    assert_equal ["step.reported"], s.anomalies.map { |a| a[:type] }
  end

  # A script.started for another step, or one after a turn opened in this
  # step, does not make it a script step.
  def test_script_started_makes_an_unmarked_step_a_script_step_only_before_any_turn
    other = fold(started.first(3) + [ev("script.started", "step" => "verify"), report(author: "runner")])
    assert_nil other.report

    after_turn = fold(started + [ev("turn.ended", "role" => "dev", "turn" => 1, "outcome" => "no_result"),
                                 ev("script.started", "step" => "build"), report(author: "runner")])
    assert_nil after_turn.report
  end

  # A forger appends a script.started and a runner step.reported into a new
  # agent step before its first turn. The step is marked script: false, so
  # the legacy rule does not apply.
  def test_runner_report_in_a_step_marked_not_script_is_rejected_even_after_a_script_started
    events = started.first(2) +
             [ev("step.entered", "from" => nil, "to" => "build", "trigger" => "start", "turn" => 0, "script" => false),
              ev("script.started", "step" => "build", "command" => "x"), report(author: "runner")]
    s = fold(events)
    assert_nil s.report
    assert_equal ["runner step.reported in step build, which is not a script step; ignored"],
                 s.anomalies.map { |a| a[:reason] }
  end

  def test_runner_report_in_an_unmarked_step_before_any_turn_after_a_script_started_is_still_accepted
    events = started.first(3) + [ev("script.started", "step" => "build", "command" => "x"), report(author: "runner")]
    s = fold(events)
    assert_equal "done", s.report["exit"]
    assert_empty s.anomalies
  end

  def blocked_run
    [ev("workflow.bound", "workflow" => "fix", "digest" => "d"), ev("run.started", "cause" => "start"),
     ev("step.entered", "from" => nil, "to" => "deliver", "trigger" => "start", "turn" => 0, "script" => true),
     ev("run.ended", "cause" => "blocked", "reason" => "script_failed", "rc" => 1)]
  end

  def dismissal(author: "owner") = ev("run.dismissed", { "note_ref" => "" }, author: author)

  # verified: the seqs a signature check passed (Signatures.verified).
  def test_a_verified_owner_dismissal_after_a_blocked_end_marks_the_run_dismissed
    events = blocked_run + [first = dismissal, second = dismissal]
    s = Wf::Projection.fold(events, verified: [first["seq"], second["seq"]])
    assert_equal({ seq: first["seq"], note_ref: "" }, s.dismissed)
    assert_equal [:blocked, "script_failed"], [s.state, s.blocked_reason]
    assert_equal ["run r-1 was already dismissed at ##{first["seq"]}; ignored"], s.anomalies.map { |a| a[:reason] }
  end

  def test_a_dismissal_that_does_not_count_is_an_anomaly
    unsigned = blocked_run + [d = dismissal]
    assert_nil fold(unsigned).dismissed
    assert_equal ["the event is not signed by the run's owner key; ignored"], fold(unsigned).anomalies.map { |a| a[:reason] }

    agent = blocked_run + [d = dismissal(author: "agent:r-1/dev")]
    s = Wf::Projection.fold(agent, verified: [d["seq"]])
    assert_nil s.dismissed
    assert_equal ["agent:r-1/dev may not write run.dismissed; ignored"], s.anomalies.map { |a| a[:reason] }

    early = blocked_run.first(3) + [d = dismissal]
    s = Wf::Projection.fold(early, verified: [d["seq"]])
    assert_nil s.dismissed
    assert_equal ["run.dismissed before the run ended blocked; ignored"], s.anomalies.map { |a| a[:reason] }

    done = blocked_run.first(3) + [ev("run.ended", "cause" => "done", "rc" => 0), d = dismissal]
    assert_nil Wf::Projection.fold(done, verified: [d["seq"]]).dismissed
  end

  def test_only_the_first_principal_bound_per_role_counts
    events = [ev("workflow.bound", "workflow" => "fix", "digest" => "d"), ev("run.started", "cause" => "start"),
              ev("principal.bound", "role" => "owner", "key_id" => "k1", "public_key" => "pk1"),
              ev("principal.bound", "role" => "owner", "key_id" => "k2", "public_key" => "pk2")]
    s = fold(events)
    assert_equal({ "owner" => "k1" }, s.principals)
    assert_equal [4], s.anomalies.map { |a| a[:seq] }
  end

  # Cycle trust-and-step-hooks 03: an owner step answered through a hook.
  VIA = { "hook" => "github", "author" => "octocat", "url" => "https://example.test/1" }.freeze

  def owner_step
    [ev("workflow.bound", "workflow" => "fix", "digest" => "d"), ev("run.started", "cause" => "start"),
     ev("principal.bound", "role" => "owner", "key_id" => "k1", "public_key" => "pk"),
     ev("step.entered", "from" => nil, "to" => "approve", "trigger" => "start", "turn" => 0),
     ev("turn.started", "role" => "owner", "turn" => 1)]
  end

  def via_report(via, step: "approve", author: "owner")
    ev("step.reported", { "step" => step, "exit" => "done", "text_ref" => "abc", "via" => via }, author: author)
  end

  def test_via_on_an_owners_report_is_kept_once_the_step_is_left
    events = owner_step + [r = via_report(VIA)]
    s = Wf::Projection.fold(events, verified: [r["seq"]])
    assert_equal({ hook: "github", author: "octocat", url: "https://example.test/1" }, s.report["via"])
    s = Wf::Projection.fold(events + [leave("approve", "done")], verified: [r["seq"]])
    assert_equal({ hook: "github", author: "octocat", url: "https://example.test/1" }, s.completed.last["via"])
    assert_empty s.anomalies
  end

  def test_a_malformed_via_on_an_owners_report_is_an_anomaly
    ["github", false, { "author" => "octocat" }, { "hook" => "github", "author" => 7 }, VIA.merge("url" => 3)].each do |via|
      events = owner_step + [r = via_report(via)]
      s = Wf::Projection.fold(events, verified: [r["seq"]])
      assert_nil s.report, via.inspect
      assert_equal ["via #{via.inspect} is not a hook and an author; ignored"], s.anomalies.map { |a| a[:reason] }
    end
  end

  def test_an_agents_via_is_ignored
    [VIA, "github"].each do |via|
      s = fold(started + [via_report(via, step: "build", author: "agent:r-1/dev"), leave("build", "done")])
      assert_equal "done", s.completed.last["exit"]
      refute s.completed.last.key?("via")
      assert_empty s.anomalies
    end
  end

  # Cycle prompt-shaping 01: what a role's session has not been shown.
  def leave(from, to, trigger = "done") = ev("step.entered", "from" => from, "to" => to, "trigger" => trigger, "turn" => 1)

  def turn(role) = ev("turn.started", "role" => role, "turn" => 1)

  def test_a_role_with_no_turn_is_shown_every_completed_step
    s = fold(started + [report, leave("build", "review")])
    assert s.fresh_for?("reviewer")
    assert_equal %w[build], s.unseen_by("reviewer").map { |c| c["step"] }
  end

  def test_a_reused_session_is_shown_only_what_others_reported_since_its_last_turn
    events = started + [report,
                        ev("step.entered", "from" => "build", "to" => "review", "trigger" => "done", "turn" => 1,
                                           "exits" => %w[approve changes blocked]),
                        ev("session.opened", "role" => "reviewer", "tab_id" => "t2", "pane_id" => "p2"), turn("reviewer"),
                        report("approve", step: "review", author: "agent:r-1/reviewer"),
                        ev("step.entered", "from" => "review", "to" => "verify", "trigger" => "approve", "turn" => 1,
                                           "script" => true),
                        report("failed", step: "verify", author: "runner"), leave("verify", "build", "failed")]
    s = fold(events)
    refute s.fresh_for?("dev")
    assert_equal %w[review verify], s.unseen_by("dev").map { |c| c["step"] }
    assert_equal %w[verify], s.unseen_by("reviewer").map { |c| c["step"] }
  end

  def test_a_replaced_tab_is_shown_all_then_only_new
    events = started + [report, leave("build", "review"), turn("reviewer"),
                        report("done", step: "review", author: "agent:r-1/reviewer"), leave("review", "build"),
                        ev("session.opened", "role" => "dev", "tab_id" => "t3", "pane_id" => "p3")]
    s = fold(events)
    assert s.fresh_for?("dev"), "a turn.started before the session.opened belongs to the old tab"
    assert_equal %w[build review], s.unseen_by("dev").map { |c| c["step"] }

    s = fold(events + [turn("dev"), report, leave("build", "review"), turn("reviewer"),
                       report("done", step: "review", author: "agent:r-1/reviewer"), leave("review", "build")])
    refute s.fresh_for?("dev")
    assert_equal %w[review], s.unseen_by("dev").map { |c| c["step"] }
  end

  def test_a_rejected_report_is_never_shown
    s = fold(started + [report("maybe"), report, leave("build", "review")])
    assert_equal 1, s.unseen_by("reviewer").size
  end
  # Cycle daemon 02: the read side of the D4 events (hand-written logs).
  def paused(why: "maintenance", waiting: nil)
    ev("run.paused", { "by" => "owner", "why" => why, "stop" => "s-1a2b", "waiting" => waiting }).merge("ts" => "2026-12-04T08:58:00Z")
  end

  def test_a_log_ending_run_paused_folds_to_paused_with_its_payload
    s = fold(started + [paused])
    assert_equal :paused, s.state
    assert_equal({ at: "2026-12-04T08:58:00Z", by: "owner", why: "maintenance", stop: "s-1a2b", waiting: nil, seq: 7 },
                 s.paused)
    refute s.running?
    assert s.turn_open, "the open turn stays as it is"
    assert_empty s.anomalies
    assert_equal fold(started).to_h.keys, s.to_h.keys
  end

  def test_a_resume_after_a_pause_is_running_with_paused_cleared
    s = fold(started + [paused, ev("run.resumed", "by" => "owner", "paused_seq" => 7),
                        ev("run.started", "cause" => "resume")])
    assert_equal :running, s.state
    assert_nil s.paused
    assert_empty s.anomalies
  end

  def test_recovered_and_not_resumed_are_not_anomalies
    s = fold(started + [ev("run.recovered", "by" => "daemon", "step" => "build", "kind" => "agent", "rerun" => false,
                           "last_event_at" => "2026-12-04T08:00:00Z")])
    assert_equal :running, s.state
    not_resumed = ev("run.not_resumed", "by" => "daemon", "cause" => "recover", "reason" => "herdr is not running")
    s = fold(started + [not_resumed.merge("ts" => "2026-12-04T09:00:00Z")])
    assert_equal :running, s.state
    assert_equal({ cause: "recover", reason: "herdr is not running", at: "2026-12-04T09:00:00Z" }, s.not_resumed)
    assert_empty s.anomalies
    assert_nil fold(started + [not_resumed, ev("run.started", "cause" => "resume")]).not_resumed
  end

  def test_a_log_without_the_new_events_has_no_paused_or_not_resumed
    s = fold(started)
    assert_nil s.paused
    assert_nil s.not_resumed
  end

  # Cycle detach 02 (Q3): the move to the daemon changes no state; the
  # daemon's run.started{cause: resume} follows it.
  def test_a_detach_changes_no_state
    detached = ev("run.detached", "by" => "owner", "via" => "command", "step" => "build", "waiting" => nil)
    s = fold(started + [detached])
    assert_equal fold(started).to_h, s.to_h
    assert_empty s.anomalies
  end
end
