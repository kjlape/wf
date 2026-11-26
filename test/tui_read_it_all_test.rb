# frozen_string_literal: true

require "test_helper"
require "wf/tui"

# tui-v2 02: the form's question and a blocked run's text, in full, in the pager.
class TuiReadItAllTest < Minitest::Test
  E = Wf::Views::Inbox::Entry
  NOW = Time.utc(2026, 11, 18, 12, 0, 0)
  DIFF = ["This change touches the delivery gate; read it before you merge:", *(1..40).map { |i| "+line #{i}" }].join("\n")

  def waiting(question = DIFF)
    E.new(kind: :waiting, run: "r-1", step: "gate", question: question, exits: %w[merge stop], waiting: 60,
          bound_key_id: "k", read_only: false)
  end

  def blocked(text) = E.new(kind: :blocked, run: "r-2", step: "deliver", reason: "exit_escalate", text: text)

  def app(*entries)
    Wf::Tui::App.new(owner_key_id: "k", state_dir: "/s", height: 16, width: 60)
                .update(Wf::Tui::App::Poll.new(entries: entries, now: NOW))
  end

  def frame(a, width: 60, height: 16) = Wf::Tui::Frame.build(a, width: width, height: height).map(&:rstrip)

  def test_ctrl_o_in_the_form_opens_the_full_question_and_esc_restores_the_form
    form = app(waiting).update(:enter).update(:tab).update("n").update("o")
    form = form.with(form: form.form.with(message: "wf: nothing was recorded."))
    paged = form.update(:open)
    assert_equal :pager, paged.mode
    assert_equal "r-1  gate  question", paged.pager.title
    assert_equal DIFF, paged.pager.text
    back = paged.update(:down).update(:escape)
    assert_equal :form, back.mode
    assert_nil back.pager
    assert_equal "no", back.text
    assert_equal "stop", back.form.exit
    assert_equal "wf: nothing was recorded.", back.form.message
    assert_equal :inbox, back.update(:escape).mode
  end

  def test_ctrl_o_from_a_form_opened_on_the_run_view_returns_to_the_form_then_the_run_view
    a = app(waiting).update("v").update("a")
    assert_equal :form, a.mode
    back = a.update(:open).update(:escape)
    assert_equal :form, back.mode
    assert_equal :run, back.update(:escape).mode
  end

  def test_enter_on_a_blocked_entry_opens_its_text_and_esc_goes_back_to_the_inbox
    a = app(blocked("not delivered: the gate\nmore\n")).update(:enter)
    assert_equal :pager, a.mode
    assert_equal "r-2  deliver  blocked: exit_escalate", a.pager.title
    assert_equal "not delivered: the gate\nmore\n", a.pager.text
    lines = frame(a)
    assert_includes lines, "not delivered: the gate"
    assert_includes lines, "more"
    back = a.update(:escape)
    assert_equal :inbox, back.mode
    assert_nil back.pager
  end

  def test_a_blocked_entry_with_no_text_gives_the_notice
    [nil, ""].each do |text|
      a = app(blocked(text)).update(:enter)
      assert_equal :inbox, a.mode
      assert_equal "r-2 is blocked (exit_escalate); see wf show r-2", a.notice
    end
  end

  def test_a_step_result_pager_still_returns_to_the_run_view
    pager = Wf::Tui::App::Pager.new(title: "t", text: "x")
    a = app.with(mode: :pager, pager: pager, viewing: "r-1").update(:escape)
    assert_equal :run, a.mode
  end

  def test_a_cut_question_ends_with_the_read_all_line
    lines = frame(app(waiting).update(:enter))
    n = Wf::Tui::App::Pager.new(title: "", text: DIFF).lines(60).size
    i = lines.index("[ctrl-o reads all #{n} lines]")
    refute_nil i, lines.inspect
    assert_equal "", lines[i + 1]
    assert lines[i + 2].start_with?("exit:"), lines[i + 2]
    assert_includes lines.last(2).join(" "), "ctrl-o read all", "the bar wraps at 60 columns"
  end

  def test_a_question_that_fits_has_no_read_all_line
    lines = frame(app(waiting("Merge it?")).update(:enter))
    refute(lines.any? { |l| l.include?("reads all") })
    assert_includes lines, "Merge it?"
  end

  def test_the_reply_form_cuts_its_question_the_same_way
    e = E.new(kind: :asked, run: "r-3", step: "build", role: "dev", question: DIFF, waiting: 1, bound_key_id: "k",
              read_only: false)
    a = app(e).update(:enter)
    assert_equal :reply, a.form.kind
    assert_includes frame(a), "[ctrl-o reads all 42 lines]"
    assert_includes frame(a).last(2).join(" "), "ctrl-o read all"
    assert_equal "r-3  build  question", a.update(:open).pager.title
  end

  def test_ctrl_o_maps_to_open
    r, w = IO.pipe
    w.write("\x0f")
    assert_equal :open, Wf::Tui::Input.new(r).next_event(0.1)
  ensure
    r&.close
    w&.close
  end
end
