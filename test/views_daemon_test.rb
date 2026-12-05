# frozen_string_literal: true

require "test_helper"

# Cycle daemon 01: a run line, everywhere the daemon lists runs (D10). Pure:
# the run's projection and its log in, one line out.
class ViewsDaemonTest < Minitest::Test
  NOW = Time.utc(2026, 12, 5, 9, 30, 0)

  def state(**fields)
    s = Wf::Projection.initial
    s.workflow = "feedback"
    s.state = :running
    s.step = "build_1"
    fields.each { |k, v| s[k] = v }
    s
  end

  def event(seq, type, payload, ts: "2026-12-05T09:00:00Z")
    { "seq" => seq, "type" => type, "author" => "runner", "ts" => ts, "payload" => payload }
  end

  def entered(seq = 1) = event(seq, "step.entered", { "to" => "build_1" })

  def line(s, events = [entered], held: false) = Wf::Views::Daemon.run_line("r-7a2e@acme/storefront", s, events, now: NOW, held: held)

  def test_an_agent_turn_names_its_role_and_where_it_runs
    s = state(turn_open: true, turn_role: "dev")
    assert_equal "r-7a2e@acme/storefront   feedback   build_1   agent turn (dev)   in a terminal", line(s)
  end

  def test_a_run_the_daemon_holds_says_nothing_of_a_terminal
    s = state(turn_open: true, turn_role: "dev")
    assert_equal "r-7a2e@acme/storefront   feedback   build_1   agent turn (dev)", line(s, held: true)
  end

  def test_a_running_script_names_its_command_and_age
    s = state(step: "verify_3")
    events = [entered, event(2, "script.started", { "step" => "verify_3", "command" => "bin/test" },
                             ts: "2026-12-05T09:26:00Z")]
    assert_match(/verify_3   script \(bin\/test\) 4m   in a terminal\z/, line(s, events))
  end

  def test_a_finished_script_is_not_running
    s = state(step: "verify_3")
    events = [entered, event(2, "script.started", { "step" => "verify_3", "command" => "bin/test" }),
              event(3, "script.ended", { "step" => "verify_3", "exit_code" => 0 })]
    refute_match(/script/, line(s, events))
  end

  def test_an_open_owner_step_waits_on_the_owner
    s = state(step: "approve", turn_open: true, turn_role: "owner", principals: { "owner" => "k1" })
    assert_match(/approve   waiting on the owner   in a terminal\z/, line(s))
  end

  def test_an_unanswered_question_waits_on_the_owner
    s = state(turn_open: true, turn_role: "dev",
              question: { seq: 4, role: "dev", answer_ref: nil, delivered: false })
    assert_match(/build_1   waiting on the owner   in a terminal\z/, line(s))
  end

  def test_a_paused_run_says_when_and_why
    s = state(state: :paused)
    events = [entered, event(5, "run.paused", { "by" => "owner", "why" => "maintenance", "stop" => "s-1a2b",
                                                "waiting" => nil }, ts: "2026-12-04T08:58:00Z")]
    at = Time.utc(2026, 12, 4, 8, 58).localtime.strftime("%Y-%m-%d %H:%M")
    assert_equal "r-7a2e@acme/storefront   feedback   paused #{at} by the owner (maintenance)", line(s, events)
  end
end
