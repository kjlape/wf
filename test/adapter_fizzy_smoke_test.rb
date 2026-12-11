# frozen_string_literal: true

require "test_helper"
require "open3"
require "json"
require "securerandom"
require "time"

# Inbox hooks 08 and 09, opt-in: the Fizzy adapter against real Fizzy,
# through the owner's `fizzy` login. Skips unless WF_SMOKE_FIZZY_BOARD names a
# throwaway board (its name or id) and `fizzy auth status` succeeds. It
# forwards a question, deletes one option comment and forwards again (the
# comment comes back, once), polls (the option comments come back as
# signals), then closes the card. It leaves one closed card on that board.
#
# With WF_SMOKE_WAIT=<seconds> it also prints the card's URL and waits up to
# that long for a person to 👍 an option comment there, then checks that poll
# reports the 👍 with who gave it, the poll's time and at_is_poll_time. The
# default, 0, skips the wait. Run with: rake smoke:hooks
class AdapterFizzySmokeTest < Minitest::Test
  ADAPTER = File.expand_path("../adapters/fizzy/wf-hook-fizzy", __dir__)

  def setup
    @board = ENV.fetch("WF_SMOKE_FIZZY_BOARD", "")
    skip "WF_SMOKE_FIZZY_BOARD names no throwaway board" if @board.empty?
    _, _, st = Open3.capture3("fizzy", "auth", "status")
    skip "fizzy is not logged in" unless st.success?
  rescue Errno::ENOENT
    skip "fizzy is not installed"
  end

  def call(request)
    out, err, st = Open3.capture3(ADAPTER, stdin_data: JSON.generate(request))
    assert st.success?, err
    JSON.parse(out).tap { |r| refute r.key?("error"), r["error"] }
  end

  def fizzy(*args)
    out, err, st = Open3.capture3("fizzy", *args, "--quiet")
    assert st.success?, err
    JSON.parse(out)
  end

  def test_a_question_round_trip_on_a_real_board
    key = "smoke-#{SecureRandom.hex(3)}:1@example/app"
    hook = { "name" => "fizzy", "settings" => { "board" => @board } }
    question = { "key" => key, "project" => "example/app", "run" => key[/\A[^:]+/], "seq" => 1,
                 "workflow" => "fix", "step" => "build", "role" => "dev",
                 "text" => "wf smoke test: tabs or spaces?\nSafe to ignore; it closes itself.",
                 "options" => [{ "label" => "Spaces", "description" => "matches the rest" },
                               { "label" => "Tabs", "description" => nil }],
                 "asked_at" => Time.now.utc.iso8601 }
    forward = { "protocol" => 1, "verb" => "forward", "hook" => hook, "question" => question }

    item = call(forward)
    card = fizzy("card", "show", item["ref"])
    assert_includes card["description"], "wf:key #{key}", "the key marker survives Fizzy's rich text"
    comments = fizzy("comment", "list", "--card", item["ref"], "--all").map { |c| c.dig("body", "plain_text") }
    assert_equal [true, true], [1, 2].map { |n| comments.any? { |t| t.include?("wf:option #{n}") } }
    assert_equal item, call(forward), "a second forward finds the card by its marker"

    second = fizzy("comment", "list", "--card", item["ref"], "--all").find { |c| c.dig("body", "plain_text").include?("wf:option 2") }
    _, err, st = Open3.capture3("fizzy", "comment", "delete", second["id"], "--card", item["ref"])
    assert st.success?, err
    assert_equal item, call(forward), "a forward of a card missing an option comment"
    options = fizzy("comment", "list", "--card", item["ref"], "--all").map { |c| c.dig("body", "plain_text")[/wf:option (\d+)/, 1] }
    assert_equal %w[1 2], options.compact.sort, "the missing option comment is back, once"

    poll_item = { "key" => key, "ref" => item["ref"] }
    poll = { "protocol" => 1, "verb" => "poll", "hook" => hook, "items" => [poll_item] }
    comments = call(poll)["signals"].select { |s| s["kind"] == "comment" }
    assert_equal [1, 2], comments.map { |c| c["option"] }.sort
    comments.each do |c|
      assert_equal key, c["key"]
      refute_empty c["id"]
      assert_includes c["url"], "/cards/#{item["ref"]}"
      assert_includes c["author"], "@"
      Time.iso8601(c["at"])
    end
    wait_for_a_thumbs_up(poll, item["url"], comments.map { |c| c["id"] })

    close = { "protocol" => 1, "verb" => "close", "hook" => hook, "item" => { "key" => key, "ref" => item["ref"] },
              "outcome" => { "kind" => "run_ended", "text" => "Closed by wf's smoke test." } }
    assert_equal({}, call(close))
    assert fizzy("card", "show", item["ref"])["closed"]
    assert_equal({}, call(close), "closing a closed card is fine")
    assert_equal item, call(forward), "a closed card is still found by its marker"
  end

  def wait_for_a_thumbs_up(poll, url, option_ids)
    wait = ENV.fetch("WF_SMOKE_WAIT", "0").to_i
    return if wait <= 0

    puts "\n  👍 an option comment on #{url} within #{wait}s"
    deadline = Time.now + wait
    thumbs = []
    while thumbs.empty? && Time.now < deadline
      sleep 5
      thumbs = call(poll)["signals"].select { |s| s["kind"] == "thumbs_up" }
    end
    refute_empty thumbs, "no 👍 reported within #{wait}s"
    thumb = thumbs.first
    assert_includes option_ids, thumb["comment_id"]
    assert_includes thumb["by"], "@"
    assert thumb["at_is_poll_time"]
    assert_in_delta Time.now.to_i, Time.iso8601(thumb["at"]).to_i, 60
  end
end
