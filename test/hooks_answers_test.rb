# frozen_string_literal: true

require "test_helper"

# Inbox hooks 03: the rules that turn an item's remote signals into one owner
# answer (Hooks::Answers.decide, pure). The 👍 is the send button: a
# whitelisted 👍 on an option picks it, with the same person's earlier
# comments as its note; a 👍 on one's own comment answers outside the
# options; a bare comment answers only a question without options. The first
# completed answer wins; anything else is ignored and noted.
class HooksAnswersTest < Minitest::Test
  KEY = "r-1:6@alpha"
  WHITELIST = %w[octocat hubot].freeze

  def comment(id, author, at, text: "comment #{id}", option: nil)
    { "key" => KEY, "kind" => "comment", "id" => id, "author" => author, "text" => text, "at" => "2026-12-10T10:#{at}Z",
      "url" => "https://example.invalid/12##{id}", "option" => option }
  end

  def up(comment_id, by, at) = { "key" => KEY, "kind" => "thumbs_up", "comment_id" => comment_id, "by" => by,
                                 "at" => "2026-12-10T10:#{at}Z" }

  def options = [comment("o1", "bot", "00:00", text: "1. Spaces", option: 1), comment("o2", "bot", "00:01", text: "2. Tabs", option: 2)]

  def decide(signals, count: 2, whitelist: WHITELIST)
    Wf::Hooks::Answers.decide(signals, whitelist: whitelist, options: count).except(:since)
  end

  def answer(text, pick, author, at, id)
    { text: text, pick: pick, author: author, at: "2026-12-10T10:#{at}Z", id: id }
  end

  def test_a_whitelisted_thumbs_up_on_an_option_picks_it_without_a_note
    assert_equal({ answer: answer("", 2, "octocat", "05:00", "thumbs_up:o2:octocat"), ignored: [] },
                 decide([*options, up("o2", "octocat", "05:00")]))
  end

  def test_the_same_persons_earlier_comments_are_the_note_and_later_ones_are_not
    signals = [*options, comment("c2", "octocat", "03:00", text: "and fix .editorconfig "),
               comment("c1", "octocat", "02:00", text: "Tabs, please."), comment("c3", "hubot", "02:30", text: "not mine"),
               up("o2", "octocat", "05:00"), comment("c4", "octocat", "06:00", text: "too late")]
    assert_equal({ answer: answer("Tabs, please.\n\nand fix .editorconfig", 2, "octocat", "05:00", "thumbs_up:o2:octocat"),
                   ignored: [] }, decide(signals))
  end

  def test_a_thumbs_up_on_ones_own_comment_answers_outside_the_options
    signals = [*options, comment("c1", "octocat", "02:00", text: "Neither: use the formatter."), up("c1", "OctoCat", "03:00")]
    assert_equal answer("Neither: use the formatter.", nil, "OctoCat", "03:00", "thumbs_up:c1:octocat"), decide(signals)[:answer]
  end

  def test_a_bare_comment_answers_only_a_question_without_options
    assert_equal({ answer: nil, ignored: [] }, decide([*options, comment("c1", "octocat", "02:00")]))

    assert_equal answer("Port 8080.", nil, "octocat", "02:00", "comment:c1"),
                 decide([comment("c1", "octocat", "02:00", text: "Port 8080.")], count: 0)[:answer]
    # A 👍 on one's own comment works there too; the comment itself came first.
    signals = [comment("c1", "octocat", "02:00", text: "Port 8080."), up("c1", "octocat", "03:00")]
    assert_equal({ answer: answer("Port 8080.", nil, "octocat", "02:00", "comment:c1"), ignored: [] }, decide(signals, count: 0))
  end

  def test_the_first_completed_answer_wins_and_later_ones_are_noted
    signals = [*options, up("o1", "hubot", "09:00"), up("o2", "octocat", "05:00"), comment("c1", "hubot", "07:00"),
               up("c1", "hubot", "08:00"), up("o2", "hubot", "10:00")]
    result = decide(signals)
    assert_equal answer("", 2, "octocat", "05:00", "thumbs_up:o2:octocat"), result[:answer]
    assert_equal [{ id: "thumbs_up:c1:hubot", author: "hubot", why: "an answer was already taken" },
                  { id: "thumbs_up:o1:hubot", author: "hubot", why: "an answer was already taken" },
                  { id: "thumbs_up:o2:hubot", author: "hubot", why: "an answer was already taken" }], result[:ignored]
  end

  def test_others_and_a_thumbs_up_on_another_persons_comment_are_noted
    signals = [*options, up("o1", "mallory", "02:00"), comment("c1", "mallory", "01:00"), comment("c2", "hubot", "01:30"),
               up("c2", "octocat", "03:00")]
    assert_equal({ answer: nil,
                   ignored: [{ id: "comment:c1", author: "mallory", why: "not on the whitelist" },
                             { id: "thumbs_up:o1:mallory", author: "mallory", why: "not on the whitelist" },
                             { id: "thumbs_up:c2:octocat", author: "octocat",
                               why: "a 👍 on another person's comment answers nothing" }] },
                 decide(signals))
  end

  def test_a_comment_made_at_the_thumbs_ups_own_time_is_not_before_it
    assert_equal "", decide([*options, comment("c1", "octocat", "05:00"), up("o1", "octocat", "05:00")])[:answer][:text]
  end

  def test_a_comment_without_text_answers_nothing_and_does_not_block_a_later_one
    signals = [comment("c1", "octocat", "01:00", text: " "), up("c1", "octocat", "01:30"), comment("c2", "octocat", "02:00", text: "8080")]
    assert_equal "8080", decide(signals, count: 0)[:answer][:text]
  end

  def test_an_out_of_range_option_and_a_thumbs_up_on_a_missing_comment_answer_nothing
    signals = [comment("o3", "bot", "00:00", option: 3), up("o3", "octocat", "02:00"), up("gone", "octocat", "03:00")]
    assert_equal({ answer: nil, ignored: [] }, decide(signals))
  end
  # The Kelvin sign folds to a k, and another's address with one isn't the
  # owner's: only ASCII letters match in either case.
  def test_a_name_that_only_looks_alike_is_another_person
    real, alike = "kim@example.com", "\u212Aim@example.com"
    signals = [*options, comment("c1", alike, "01:00"), up("c1", alike, "02:00"), up("o1", alike, "03:00")]
    result = decide(signals, whitelist: [real])
    assert_equal [nil, ["not on the whitelist"]], [result[:answer], result[:ignored].map { |i| i[:why] }.uniq]
    assert_nil decide(signals.map { |s| JSON.parse(JSON.generate(s).gsub(alike, real)) }, whitelist: [alike])[:answer]
    assert_nil decide([comment("c1", alike, "01:00")], count: 0, whitelist: [real])[:answer]

    # Nor is what the one says the other's.
    result = decide([*options, comment("c1", alike, "01:00"), up("c1", real, "02:00"), up("o1", real.upcase, "03:00")], whitelist: [real, alike])
    assert_equal ["", 1, "KIM@EXAMPLE.COM"], result[:answer].values_at(:text, :pick, :author)
    assert_equal ["a 👍 on another person's comment answers nothing"], result[:ignored].map { |i| i[:why] }
  end
end
