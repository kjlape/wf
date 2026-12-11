# frozen_string_literal: true

require "test_helper"

# Trust and step hooks 14: what's said on a trust request (Hooks::Reactions).
# Only a whitelisted person's reaction to its "React here" comment counts.
class HooksReactionsTest < Minitest::Test
  ELSEWHERE = %(only a 👍 or 👎 on "React here" counts)
  OFF = "not on the whitelist"

  def at(minute) = format("2026-12-11T09:%02d:00Z", minute)
  def react(id = "r", **over) = comment(id, "React here", by: "wf-bot", "react" => true, **over)

  def comment(id, text = "hello", by: "octocat", minute: 0, **over)
    { "key" => "k", "kind" => "comment", "id" => id, "author" => by, "text" => text, "at" => at(minute), **over }
  end

  def up(minute, by: "octocat", on: "r") = { "key" => "k", "kind" => "thumbs_up", "comment_id" => on, "by" => by, "at" => at(minute) }
  def down(minute, **over) = up(minute, **over).merge("kind" => "thumbs_down")

  def decide(*signals, whitelist: %w[octocat hubot], held: nil)
    Wf::Hooks::Reactions.decide(signals, whitelist: whitelist, held: held)
  end

  def answer(...) = decide(...)[:answer]&.values_at(:pick, :author, :at)
  def ignored(...) = decide(...)[:ignored].map { |i| i.values_at(:author, :why) }

  def test_the_earliest_whitelisted_reaction_on_the_react_comment_wins
    assert_equal ["approve", "octocat", at(2)], answer(react, down(3), up(2), up(4, by: "hubot"))
    assert_equal ["decline", "hubot", at(1)], answer(react, up(2), down(1, by: "hubot"))
    assert_equal({ answer: { text: "", pick: "approve", author: "octocat", at: at(2), id: "thumbs_up:r:octocat" }, ignored: [], since: at(3) },
                 decide(react, up(2), down(3)))
  end

  # Where the service doesn't say when, both may be timed alike.
  def test_a_thumbs_down_wins_at_the_same_time
    assert_equal "decline", answer(react, up(2), down(2))[0]
    assert_equal "decline", answer(react, up(2, by: "hubot"), down(2))[0]
    assert_equal "decline", answer(react, up(1), up(3), down(3), held: { author: "octocat", since: at(1) })[0]
  end

  def test_a_reaction_on_anything_else_answers_nothing_and_is_noted_once
    signals = [react, comment("c"), up(1, on: "c"), down(2, on: "c"), up(3, on: "nowhere")]
    assert_nil answer(*signals)
    assert_equal [["octocat", ELSEWHERE]] * 3, ignored(*signals)
    ids = decide(*signals)[:ignored].map { |i| i[:id] }
    assert_equal %w[thumbs_up:c:octocat thumbs_down:c:octocat thumbs_up:nowhere:octocat], ids
    assert_equal ids, decide(*signals)[:ignored].map { |i| i[:id] }
    assert_equal ["approve", "octocat", at(4)], answer(*signals, up(4))
  end

  def test_a_comment_answers_nothing
    result = decide(react, comment("c", "👍"), comment("d", "React here\n\n👍 yes", minute: 1), comment("e", by: "mallory"))
    assert_equal({ answer: nil, ignored: [], since: nil }, result)
  end

  def test_one_not_on_the_whitelist_is_noted
    assert_nil answer(react, up(1, by: "mallory"), down(2, by: "mallory"))
    assert_equal [["mallory", OFF]] * 2, ignored(react, up(1, by: "mallory"), up(2, by: "mallory", on: "c"))
    assert_equal ["approve", "octocat", at(5)], answer(react, down(1, by: "mallory"), up(5))
  end

  def test_a_reaction_taken_back_does_not_count
    assert_equal ["approve", "hubot", at(3)], answer(react, up(3, by: "hubot"), held: { author: "octocat", since: at(1) })
    assert_nil answer(react, held: { author: "octocat", since: at(1) })
  end

  # As held answers do.
  def test_a_held_one_follows_its_authors_latest_choice
    held = { author: "Octocat", since: at(2) }
    assert_equal ["approve", "octocat", at(2)], answer(react, down(1, by: "hubot"), up(2), held: held)
    assert_equal ["decline", "octocat", at(5)], answer(react, up(2), down(5), held: held)
    assert_equal at(2), decide(react, up(2), down(5), held: held)[:since]
    # What was there as it was first held changes nothing.
    assert_equal ["approve", "octocat", at(1)], answer(react, up(1), down(2), held: held)
  end

  def test_names_match_ignoring_case
    assert_equal ["approve", "OctoCat", at(1)], answer(react, up(1, by: "OctoCat"), whitelist: %w[octocat])
    assert_equal ["approve", "octocat", at(1)], answer(react, up(1), whitelist: %w[OCTOCAT])
    # And nothing else: these are other people's names.
    assert_nil answer(react, up(1, by: "Kay"), whitelist: %w[kay])
    assert_nil answer(react, up(1, by: "straße"), whitelist: %w[strasse])
  end

  def test_an_item_without_a_react_comment_has_no_answer
    assert_nil answer(comment("r", "React here"), up(1))
    assert_nil answer(react("r", "react" => "true"), up(1))
    assert_nil answer(up(1))
    assert_nil answer(react("r"), react("s"), up(1)), "which of them can't be told"
  end
end
