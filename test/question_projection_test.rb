# frozen_string_literal: true

require "test_helper"

# The fold over question.asked, question.answered and question.delivered
# (cycle ask-the-owner 01).
class QuestionProjectionTest < Minitest::Test
  include WfTestHelpers

  def setup
    @seq = 0
  end

  def ev(type, payload = {}, author: "runner", **rest)
    payload = payload.merge(rest.transform_keys(&:to_s))
    @seq += 1
    { "seq" => @seq, "id" => "r-1:#{@seq}", "run" => "r-1", "type" => type, "author" => author, "payload" => payload }
  end

  def started(owner: true)
    [ev("workflow.bound", "workflow" => "fix", "digest" => "d"), ev("run.started", "cause" => "start"),
     (ev("principal.bound", "role" => "owner", "key_id" => "k", "public_key" => "p") if owner),
     ev("step.entered", "from" => nil, "to" => "build", "trigger" => "start", "turn" => 0),
     ev("turn.started", "role" => "dev", "turn" => 1)].compact
  end

  def ask(author: "agent:r-1/dev", step: "build", turn: 1, options: nil)
    payload = { "step" => step, "turn" => turn, "text_ref" => "q" }
    payload["options"] = options if options
    ev("question.asked", payload, author: author)
  end

  def answer(question, author: "owner", pick: nil, via: nil)
    payload = { "question" => question, "text_ref" => "a" }
    payload["pick"] = pick if pick
    payload["via"] = via if via
    ev("question.answered", payload, author: author)
  end

  OPTIONS = [{ "label" => "Spaces", "description" => "matches the repo" }, { "label" => "Tabs", "description" => nil }].freeze

  def fold(events, verified: []) = Wf::Projection.fold(events, verified: verified)

  def reasons(s) = s.anomalies.map { |a| a[:reason] }

  def test_an_accepted_ask_opens_the_question
    events = started + [q = ask]
    s = fold(events)
    assert_equal({ seq: q["seq"], id: q["id"], role: "dev", step: "build", turn: 1, text_ref: "q", answer_ref: nil,
                   answer_seq: nil, delivered: false, options: [], pick: nil, via: nil }, s.question)
    assert_empty s.anomalies
    refute s.to_h.key?(:question), "to_h is unchanged"
  end

  def test_a_question_with_options_folds_them_and_keeps_them_when_closed
    options = [{ "label" => "Spaces", "description" => "matches the repo" }, { "label" => "Tabs", "description" => nil }]
    s = fold(started + [ask(options: options)])
    assert_equal [{ label: "Spaces", description: "matches the repo" }, { label: "Tabs", description: nil }],
                 s.question[:options]

    s = fold(started + [ask(options: options), ev("step.entered", "from" => "build", "to" => "review", "trigger" => "done")])
    assert_equal %w[Spaces Tabs], s.closed_question[:options].map { |o| o[:label] }
  end

  def test_a_verified_answer_then_a_delivery
    events = started + [q = ask, a = answer(q["id"])]
    s = fold(events, verified: [a["seq"]])
    assert_equal "a", s.question[:answer_ref]
    assert_equal a["seq"], s.question[:answer_seq]
    refute s.question[:delivered]

    s = fold(events + [ev("question.delivered", "question" => q["id"])], verified: [a["seq"]])
    assert s.question[:delivered]
    assert_empty s.anomalies
  end

  def test_step_entered_closes_the_question
    events = started + [q = ask, ev("step.entered", "from" => "build", "to" => "review", "trigger" => "done")]
    s = fold(events)
    assert_nil s.question
    assert_equal q["seq"], s.closed_question[:seq]
    assert_equal "build", s.closed_question[:step]
  end

  def test_run_ended_closes_the_question
    s = fold(started + [ask, ev("run.ended", "cause" => "blocked", "reason" => "no_result", "rc" => 1)])
    assert_nil s.question
    assert_equal "build", s.closed_question[:step]
  end

  def test_a_turn_ending_keeps_the_question
    s = fold(started + [ask, ev("turn.ended", "role" => "dev", "turn" => 1, "outcome" => "no_result"),
                        ev("turn.started", "role" => "dev", "turn" => 2)])
    refute_nil s.question
  end

  def test_a_second_ask_is_an_anomaly
    events = started + [q = ask, ask]
    s = fold(events)
    assert_equal q["seq"], s.question[:seq]
    assert_equal ["this run already has an open question (asked at ##{q["seq"]})"], reasons(s)
  end

  def test_an_ask_after_the_last_answer_was_delivered_opens_a_new_question
    events = started + [q = ask, a = answer(q["id"]), ev("question.delivered", "question" => q["id"]), q2 = ask]
    s = fold(events, verified: [a["seq"]])
    assert_empty s.anomalies
    assert_equal q2["seq"], s.question[:seq]
    assert_nil s.question[:answer_ref]
  end

  def test_an_ask_from_the_wrong_role_outside_a_turn_or_without_an_owner_is_an_anomaly
    assert_equal ["role reviewer does not perform step \"build\" (dev does)"],
                 reasons(fold(started + [ask(author: "agent:r-1/reviewer")]))
    closed = started + [ev("turn.ended", "role" => "dev", "turn" => 1, "outcome" => "no_result")]
    assert_equal ["step \"build\" is not accepting a question right now (no turn is open)"], reasons(fold(closed + [ask]))
    assert_equal ["no owner is bound to this run"], reasons(fold(started(owner: false) + [ask]))
    assert_equal ["owner may not write question.asked; ignored"], reasons(fold(started + [ask(author: "owner")]))
    assert_nil fold(started + [ask(author: "runner")]).question
  end

  def test_an_ask_after_the_turns_result_is_an_anomaly
    events = started + [ev("step.reported", { "step" => "build", "exit" => "done", "text_ref" => "r" },
                           author: "agent:r-1/dev"), ask]
    assert_equal ["a result was already accepted for this turn"], reasons(fold(events))
  end

  def test_unsigned_wrong_or_closed_answers_are_anomalies
    events = started + [q = ask, a = answer(q["id"])]
    s = fold(events)
    assert_nil s.question[:answer_ref]
    assert_equal ["the event is not signed by the run's owner key; ignored"], reasons(s)

    wrong = started + [ask, w = answer("r-1:99")]
    assert_equal ["question r-1:99 is not the run's open question; ignored"], reasons(fold(wrong, verified: [w["seq"]]))

    twice = events + [b = answer(q["id"])]
    assert_equal ["question #{q["id"]} was already answered at ##{a["seq"]}; ignored"],
                 reasons(fold(twice, verified: [a["seq"], b["seq"]]))

    closed = started + [q2 = ask, ev("step.entered", "from" => "build", "to" => "review", "trigger" => "done"),
                        c = answer(q2["id"])]
    assert_equal ["question #{q2["id"]} is not the run's open question; ignored"],
                 reasons(fold(closed, verified: [c["seq"]]))
  end

  def test_a_delivery_that_names_no_open_question_is_an_anomaly
    s = fold(started + [ev("question.delivered", "question" => "r-1:9")])
    assert_equal ["question r-1:9 is not the run's open question; ignored"], reasons(s)
  end

  # Cycle structured-questions 02: the pick is the option's label.
  def test_a_pick_folds
    events = started + [q = ask(options: OPTIONS), a = answer(q["id"], pick: "Tabs")]
    s = fold(events, verified: [a["seq"]])
    assert_equal "Tabs", s.question[:pick]
    assert_equal "a", s.question[:answer_ref]
    assert_empty s.anomalies
  end

  def test_a_plain_answer_to_a_question_with_options_has_no_pick
    events = started + [q = ask(options: OPTIONS), a = answer(q["id"])]
    s = fold(events, verified: [a["seq"]])
    assert_nil s.question[:pick]
    assert_equal "a", s.question[:answer_ref]
  end

  def test_a_pick_naming_no_option_is_an_anomaly
    events = started + [q = ask(options: OPTIONS), a = answer(q["id"], pick: "tabs")]
    s = fold(events, verified: [a["seq"]])
    assert_nil s.question[:answer_ref]
    assert_equal ["pick \"tabs\" is not an option of question #{q["id"]}; ignored"], reasons(s)

    plain = started + [q = ask, a = answer(q["id"], pick: "Tabs")]
    s = fold(plain, verified: [a["seq"]])
    assert_nil s.question[:answer_ref]
    assert_equal ["pick \"Tabs\" is not an option of question #{q["id"]}; ignored"], reasons(s)
  end

  # Cycle inbox-hooks 04: an answer given through a hook says where it came from.
  VIA = { "hook" => "github", "author" => "octocat", "url" => "https://example.test/1" }.freeze

  def test_via_folds_and_is_kept_when_the_question_closes
    events = started + [q = ask, a = answer(q["id"], via: VIA)]
    s = fold(events, verified: [a["seq"]])
    assert_equal({ hook: "github", author: "octocat", url: "https://example.test/1" }, s.question[:via])
    assert_empty s.anomalies

    s = fold(events + [ev("step.entered", "from" => "build", "to" => "review", "trigger" => "done")], verified: [a["seq"]])
    assert_equal "octocat", s.closed_question[:via][:author]
  end

  def test_a_via_without_a_url_folds_a_nil_url
    events = started + [q = ask, a = answer(q["id"], via: { "hook" => "fizzy", "author" => "someone" })]
    assert_equal({ hook: "fizzy", author: "someone", url: nil }, fold(events, verified: [a["seq"]]).question[:via])
  end

  def test_an_answer_without_via_folds_as_before
    events = started + [q = ask, a = answer(q["id"])]
    s = fold(events, verified: [a["seq"]])
    assert_nil s.question[:via]
    assert_equal "a", s.question[:answer_ref]
    assert_empty s.anomalies
  end

  def test_an_unsigned_via_answer_is_an_anomaly
    events = started + [q = ask, answer(q["id"], via: VIA)]
    s = fold(events)
    assert_nil s.question[:answer_ref]
    assert_nil s.question[:via]
    assert_equal ["the event is not signed by the run's owner key; ignored"], reasons(s)
  end

  def test_a_malformed_via_is_an_anomaly
    ["github", { "author" => "octocat" }, { "hook" => "github", "author" => 7 }, VIA.merge("url" => 3)].each do |via|
      @seq = 0
      events = started + [q = ask, a = answer(q["id"], via: via)]
      s = fold(events, verified: [a["seq"]])
      assert_nil s.question[:answer_ref], via.inspect
      assert_equal ["via #{via.inspect} is not a hook and an author; ignored"], reasons(s)
    end
  end
end
