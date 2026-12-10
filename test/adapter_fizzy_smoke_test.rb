# frozen_string_literal: true

require "test_helper"
require "open3"
require "json"
require "securerandom"
require "time"

# Inbox hooks 08, opt-in: the Fizzy adapter against real Fizzy, through the
# owner's `fizzy` login. Skips unless WF_SMOKE_FIZZY_BOARD names a throwaway
# board (its name or id) and `fizzy auth status` succeeds. It leaves one
# closed card on that board. Run with: rake smoke:hooks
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

    close = { "protocol" => 1, "verb" => "close", "hook" => hook, "item" => { "key" => key, "ref" => item["ref"] },
              "outcome" => { "kind" => "run_ended", "text" => "Closed by wf's smoke test." } }
    assert_equal({}, call(close))
    assert fizzy("card", "show", item["ref"])["closed"]
    assert_equal({}, call(close), "closing a closed card is fine")
    assert_equal item, call(forward), "a closed card is still found by its marker"
  end
end
