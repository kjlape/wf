# frozen_string_literal: true

require "test_helper"
require "wf/tui"

# Wf::Tui::App's run view: inbox -> run view -> blob pager -> back, the runs
# list, and `a` from a waiting run. Pure: the loop polls the run view and
# loads blobs, and feeds them back as App::Poll and App::Loaded.
class TuiRunViewTest < Minitest::Test
  E = Wf::Views::Inbox::Entry
  V = Wf::Views::Run
  App = Wf::Tui::App
  NOW = Time.utc(2026, 11, 17, 12, 0, 0)
  REF = "a" * 64

  def waiting(run = "r-1", read_only: false)
    E.new(kind: :waiting, run: run, step: "approve", question: "Deliver it?", exits: %w[approve changes],
          waiting: 60, bound_key_id: "k", read_only: read_only)
  end

  def blocked(run = "r-2") = E.new(kind: :blocked, run: run, step: "build", reason: "no_ready")

  def view(run = "r-1")
    V::View.new(header: V::Header.new(run: run, workflow: "gated", state: :running, step: "approve", turns: 3),
                steps: [V::Step.new(step: "build", by: "dev", trigger: "start", outcome: "done", duration: 60, ref: REF),
                        V::Step.new(step: "approve", by: "human owner", human: true, trigger: "done", outcome: "open",
                                    duration: 5)],
                sessions: [], anomalies: [], tail: [])
  end

  def app(*entries)
    App.new(owner_key_id: "k", state_dir: "/s").update(App::Poll.new(entries: entries, now: NOW))
  end

  def keys(app, *events) = events.reduce(app) { |a, e| a.update(e) }
  def polled(app, view) = app.update(App::Poll.new(entries: app.entries, now: NOW, view: view))

  def test_v_opens_the_run_view_of_the_selected_entry
    a = app(blocked, waiting).update(:down).update("v")
    assert_equal :run, a.mode
    assert_equal "r-1", a.viewing
    assert_nil a.view, "the loop has not polled it yet"
    assert a.wants_poll?
    a = polled(a, view)
    refute a.wants_poll?
    assert_equal "r-1", a.view.header.run
    assert_equal 0, a.row
  end

  def test_v_on_an_empty_inbox_does_nothing
    a = app
    assert_equal a, a.update("v")
  end

  def test_up_and_down_pick_a_step_row_and_stop_at_the_ends
    a = polled(app(waiting).update("v"), view)
    assert_equal 1, keys(a, :down, :down, :down).row
    assert_equal 0, keys(a, :down, :up, :up).row
  end

  def test_a_poll_for_another_run_is_ignored
    a = app(waiting).update("v")
    assert_nil polled(a, view("r-9")).view
  end

  def test_enter_on_a_step_row_asks_for_its_blob_and_opens_the_pager
    a = polled(app(waiting).update("v"), view).update(:enter)
    assert_equal App::Load.new(run: "r-1", step: "build", ref: REF), a.load
    assert_equal :run, a.mode
    a = a.update(App::Loaded.new(ref: REF, text: "line 1\nline 2\n"))
    assert_equal :pager, a.mode
    assert_nil a.load
    assert_equal "line 1\nline 2\n", a.pager.text
    assert_equal "r-1  build", a.pager.title
    assert_equal 0, a.pager.top
  end

  def test_enter_on_a_step_without_a_result_says_so
    a = polled(app(waiting).update("v"), view).update(:down).update(:enter)
    assert_nil a.load
    assert_equal :run, a.mode
    assert_match(/approve has no result yet/, a.notice)
  end

  def test_a_blob_that_cannot_be_read_stays_on_the_run_view_with_the_error
    a = polled(app(waiting).update("v"), view).update(:enter)
    a = a.update(App::Loaded.new(ref: REF, error: "blob #{REF} not found"))
    assert_equal :run, a.mode
    assert_nil a.load
    assert_match(/not found/, a.notice)
  end

  def test_esc_goes_back_pager_to_run_view_to_inbox
    a = polled(app(waiting).update("v"), view).update(:enter).update(App::Loaded.new(ref: REF, text: "x"))
    a = a.update(:escape)
    assert_equal :run, a.mode
    assert_equal "r-1", a.view.header.run
    a = a.update(:escape)
    assert_equal :inbox, a.mode
    assert_nil a.viewing
    assert_nil a.view
    assert_equal "r-1", a.selected_run
  end

  def test_r_opens_the_runs_list_and_enter_opens_a_run
    a = app(waiting).update("r")
    assert_equal :runs, a.mode
    assert a.wants_poll?
    rows = [Wf::Views::Runs::Row.new(run: "r-2", workflow: "fix", state: :blocked, step: "build", age: 9),
            Wf::Views::Runs::Row.new(run: "r-1", workflow: "gated", state: :running, step: "approve", age: 99)]
    a = a.update(App::Poll.new(entries: a.entries, now: NOW, runs: rows))
    refute a.wants_poll?
    assert_equal "r-2", a.runs_selected
    a = a.update(:down)
    assert_equal "r-1", a.runs_selected
    assert_equal "r-1", a.update(:down).runs_selected, "stops at the end"
    a = a.update(:enter)
    assert_equal :run, a.mode
    assert_equal "r-1", a.viewing
    a = polled(a, view).update(:escape)
    assert_equal :runs, a.mode, "esc goes back to the list it came from"
    assert_equal "r-1", a.runs_selected
    assert_equal :inbox, a.update(:escape).mode
  end

  def test_a_from_a_waiting_run_you_own_opens_the_answer_form
    a = polled(app(waiting).update("v"), view).update("a")
    assert_equal :form, a.mode
    assert_equal "r-1", a.form.run
    assert_equal %w[approve changes], a.form.exits
    assert_equal :run, a.update(:escape).mode, "esc returns to the run view"
  end

  def test_an_ok_from_the_run_view_form_returns_to_the_run_view
    a = polled(app(waiting).update("v"), view).update("a").update(:submit)
    a = a.update(App::Answered.new(result: Wf::Actions::Answer::Ok.new(event: {})))
    assert_equal :run, a.mode
    assert_match(/answered r-1/, a.notice)
  end

  def test_a_on_a_run_that_is_not_waiting_for_you_says_why
    a = polled(app(blocked).update("v"), view("r-2")).update("a")
    assert_equal :run, a.mode
    assert_match(/r-2 is not waiting for an answer/, a.notice)
    a = polled(app(waiting(read_only: true)).update("v"), view).update("a")
    assert_equal :run, a.mode
    assert_match(/read-only/, a.notice)
  end

  def test_q_quits_from_the_run_view_the_runs_list_and_the_pager
    a = polled(app(waiting).update("v"), view)
    assert a.update("q").quit?
    assert app.update("r").update("q").quit?
    assert a.update(:enter).update(App::Loaded.new(ref: REF, text: "x")).update("q").quit?
  end

  # Cycle structured-questions 02: the run view's question row and its pager
  # say what the owner picked.
  def picked_question(picked:, answer:, via: nil)
    V::Question.new(step: "build", role: "dev", text: "Tabs or spaces?", answer: answer, status: :delivered, seq: 9,
                    options: [{ label: "Spaces", description: "matches the repo" }, { label: "Tabs", description: nil }],
                    picked: picked, via: via)
  end

  def test_the_question_row_says_what_was_picked
    rows = V.question_rows(picked_question(picked: "Tabs", answer: ""))
    assert_equal "    asked: Tabs or spaces?  delivered  picked: Tabs", rows.first
    assert_equal "    asked: Tabs or spaces?  delivered  picked: other",
                 V.question_rows(picked_question(picked: "other", answer: "Neither.")).first
  end

  def test_the_pager_says_what_was_picked_and_the_note
    options = "  1. Spaces — matches the repo\n  2. Tabs\n"
    assert_equal "dev asked (#9):\nTabs or spaces?\n#{options}\nThe owner picked: Tabs\n",
                 V.question_text(picked_question(picked: "Tabs", answer: ""))
    assert_equal "dev asked (#9):\nTabs or spaces?\n#{options}\nThe owner picked: Tabs\nTheir note:\nand fix it\n",
                 V.question_text(picked_question(picked: "Tabs", answer: "and fix it\n"))
    assert_equal "dev asked (#9):\nTabs or spaces?\n#{options}\nThe owner picked: other\nThe owner's answer:\nNeither.\n",
                 V.question_text(picked_question(picked: "other", answer: "Neither."))
  end

  # Cycle inbox-hooks 04: the row and the pager say which hook and who.
  VIA = { hook: "github", author: "octocat", url: "https://example.test/1" }.freeze

  def test_the_question_row_says_where_the_answer_came_from
    assert_equal "    asked: Tabs or spaces?  delivered  picked: Tabs  via github (octocat)",
                 V.question_rows(picked_question(picked: "Tabs", answer: "", via: VIA)).first
    plain = V::Question.new(step: "build", role: "dev", text: "Tabs or spaces?", answer: "Spaces.", status: :answered,
                            seq: 9, options: [], picked: nil, via: VIA)
    assert_equal ["    asked: Tabs or spaces?  answered  via github (octocat)"], V.question_rows(plain)
    refute_includes V.question_rows(picked_question(picked: "Tabs", answer: "")).first, "via"
  end

  def test_the_pager_says_where_the_answer_came_from
    options = "  1. Spaces — matches the repo\n  2. Tabs\n"
    assert_equal "dev asked (#9):\nTabs or spaces?\n#{options}\nThe owner picked: Tabs\nTheir note:\nand fix it\n" \
                 "Answered via github by octocat: https://example.test/1\n",
                 V.question_text(picked_question(picked: "Tabs", answer: "and fix it\n", via: VIA))
    assert_equal "dev asked (#9):\nTabs or spaces?\n#{options}\nThe owner picked: Tabs\nAnswered via github by octocat\n",
                 V.question_text(picked_question(picked: "Tabs", answer: "", via: VIA.merge(url: nil)))
    refute_includes V.question_text(picked_question(picked: "Tabs", answer: "")), "Answered via"
  end
end
