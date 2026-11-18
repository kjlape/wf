# frozen_string_literal: true

require "test_helper"
require "wf/tui"

# Wf::Tui::App's answer form: open, pick an exit, type, submit, cancel, and a
# rejection kept on screen. Pure: submitting only records what to answer; the
# loop runs Actions::Answer and feeds the result back as App::Answered.
class TuiFormTest < Minitest::Test
  E = Wf::Views::Inbox::Entry
  A = Wf::Actions::Answer
  NOW = Time.utc(2026, 11, 17, 12, 0, 0)

  def waiting(run = "r-1", read_only: false)
    E.new(kind: :waiting, run: run, step: "approve", question: "Deliver it?\nOr send it back?\n",
          exits: %w[approve changes], waiting: 60, bound_key_id: "k", read_only: read_only)
  end

  def blocked(run = "r-2") = E.new(kind: :blocked, run: run, step: "build", reason: "no_ready")
  def stale(run = "r-3") = E.new(kind: :stale, run: run, step: "build", last_event_at: NOW.iso8601)

  def app(*entries)
    Wf::Tui::App.new(owner_key_id: "k", state_dir: "/s").update(Wf::Tui::App::Poll.new(entries: entries, now: NOW))
  end

  def keys(app, *events) = events.reduce(app) { |a, e| a.update(e) }
  def type(app, string) = keys(app, *string.chars)

  def test_enter_on_a_waiting_entry_you_own_opens_the_form_on_the_first_exit
    a = app(waiting).update(:enter)
    assert_equal :form, a.mode
    assert_equal "r-1", a.form.run
    assert_equal "Deliver it?\nOr send it back?\n", a.form.question
    assert_equal "approve", a.form.exit
    assert_equal "", a.text
  end

  def test_tab_and_arrows_pick_an_exit_and_wrap
    a = app(waiting).update(:enter)
    assert_equal "changes", a.update(:tab).form.exit
    assert_equal "approve", keys(a, :tab, :tab).form.exit
    assert_equal "changes", a.update(:right).form.exit
    assert_equal "changes", a.update(:left).form.exit
  end

  def test_typing_is_text_even_q_and_enter_is_a_newline
    a = type(app(waiting).update(:enter), "q ok")
    a = type(a.update(:enter), "two")
    assert_equal "q ok\ntwo", a.text
    refute a.quit?
    assert_equal "q ok\ntw", a.update(:backspace).text
    assert_equal "", keys(app(waiting).update(:enter), :backspace).text
  end

  def test_submit_records_what_to_answer_and_waits
    a = type(app(waiting).update(:enter).update(:tab), "Rename it.").update(:submit)
    assert_equal Wf::Tui::App::Submit.new(run: "r-1", exit: "changes", text: "Rename it."), a.submit
    assert_equal :form, a.mode
    assert_equal a, a.update(:submit), "a second submit while one is pending does nothing"
  end

  def test_empty_text_can_be_submitted
    assert_equal "", app(waiting).update(:enter).update(:submit).submit.text
  end

  def test_ok_closes_the_form
    a = type(app(waiting).update(:enter), "fine").update(:submit)
    a = a.update(Wf::Tui::App::Answered.new(result: A::Ok.new(event: {})))
    assert_equal :inbox, a.mode
    assert_nil a.form
    assert_nil a.submit
    assert_equal "", a.text
    assert_match(/answered r-1: approve/, a.notice)
  end

  def test_a_rejection_keeps_the_form_open_with_the_message_verbatim
    a = type(app(waiting).update(:enter), "fine").update(:submit)
    msg = "wf: no owner step is waiting for an answer in run r-1.\nwf: nothing was recorded."
    a = a.update(Wf::Tui::App::Answered.new(result: A::Rejected.new(code: 67, message: msg)))
    assert_equal :form, a.mode
    assert_equal msg, a.form.message
    assert_equal "fine", a.text
    assert_nil a.submit
    refute_nil a.update(:submit).submit, "it can be submitted again"
  end

  def test_esc_cancels_and_nothing_is_submitted
    a = type(app(waiting).update(:enter), "never mind").update(:escape)
    assert_equal :inbox, a.mode
    assert_nil a.form
    assert_nil a.submit
    assert_equal "", a.text
  end

  def test_a_poll_while_the_form_is_open_keeps_it_even_if_the_entry_is_gone
    a = type(app(waiting).update(:enter), "hi").update(Wf::Tui::App::Poll.new(entries: [], now: NOW))
    assert_equal :form, a.mode
    assert_equal "r-1", a.form.run
    assert_equal "hi", a.text
  end

  def test_a_read_only_entry_never_opens_the_form
    a = app(waiting(read_only: true)).update(:enter)
    assert_equal :inbox, a.mode
    assert_nil a.form
    assert_match(/r-1 is read-only here/, a.notice)
    assert_nil a.update(:submit).submit
  end

  def test_a_blocked_entry_says_why_and_points_at_wf_show_and_a_stale_one_asks_to_resume
    a = app(blocked).update(:enter)
    assert_equal :inbox, a.mode
    assert_match(/r-2 is blocked.*see wf show r-2/, a.notice)
    # A stale entry asks to resume instead (tui 04).
    a = app(stale).update(:enter)
    assert_equal :inbox, a.mode
    assert_equal "r-3", a.confirm.run
  end

  def test_the_next_key_clears_a_notice
    assert_nil app(blocked, stale).update(:enter).update(:down).notice
  end

  def test_q_quits_from_the_inbox_and_ctrl_c_quits_from_the_form
    assert app(waiting).update("q").quit?
    assert app(waiting).update(:enter).update(:quit).quit?
  end

  def test_enter_on_an_empty_inbox_does_nothing
    a = app
    assert_equal a, a.update(:enter)
  end
end
