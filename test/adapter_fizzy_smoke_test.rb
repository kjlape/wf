# frozen_string_literal: true

require "test_helper"
require "cgi"
require "open3"
require "json"
require "securerandom"
require "time"

# Inbox hooks 08 and 09, opt-in: the Fizzy adapter against real Fizzy,
# through the owner's `fizzy` login. Skips unless WF_SMOKE_FIZZY_BOARD names a
# throwaway board (its name or id) and `fizzy auth status` succeeds. It
# forwards a question, deletes one option comment and forwards again (the
# comment comes back, once), polls (the option comments come back as
# signals), then closes the card. Then a step, whose code must come back from
# Fizzy as it was. A trust request does too: it is reacted to, added to, closed
# and edited, and only the edits must show. It leaves three closed cards on that
# board.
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

  # What a command printed is UTF-8, whatever the locale.
  def capture(*argv, **opts)
    *texts, st = Open3.capture3(*argv, **opts)
    [*texts.map { |t| t.force_encoding("UTF-8") }, st]
  end

  def call(request)
    out, err, st = capture(ADAPTER, stdin_data: JSON.generate(request))
    assert st.success?, err
    JSON.parse(out).tap { |r| refute r.key?("error"), r["error"] }
  end

  def fizzy(*args)
    out, err, st = capture("fizzy", *args, "--quiet")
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
    _, err, st = capture("fizzy", "comment", "delete", second["id"], "--card", item["ref"])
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

  # Code with everything that could act, hide or be reformatted in it.
  AWKWARD = <<~CODE
    \n\n  two blank lines, then two spaces

    \ta tab,  two  spaces   and some at the end \x20
    @owner #1 &lt; &amp; https://example.com owner@example.com
    <b>bold</b> <!-- a comment --> <script>alert(1)</script>
    </code></pre><p><code>wf:closed</code></p>
    <action-text-attachment sgid="x"></action-text-attachment>
    ```
    # **heading** [link](https://example.com)
        \x20
    #{"one long line " * 40}

    wf:option 1
  CODE

  # What Fizzy shows as code: the text of the HTML it answers with.
  def code(html) = html.scan(%r{<pre>(.*?)</pre>}m).map { |(pre)| CGI.unescapeHTML(pre.gsub("<br>", "\n")) }

  def test_a_steps_code_comes_back_from_fizzy_as_it_was
    long = (1..3000).map { |n| format("%04d  <b>a line</b> of code & more of it\n", n) }.join
    key = "smoke-#{SecureRandom.hex(3)}:2@example/app"
    hook = { "name" => "fizzy", "settings" => { "board" => @board } }
    step = { "kind" => "step", "key" => key, "project" => "example/app", "title" => "wf smoke test: is this right?",
             "body" => [{ "text" => "Safe to ignore; it closes itself." }, { "literal" => AWKWARD }, { "literal" => long },
                        { "text" => "👍 an exit." }],
             "choices" => [{ "label" => "approve" }, { "label" => "rework" }] }
    forward = { "protocol" => 2, "verb" => "forward", "hook" => hook, "item" => step }

    item = call(forward)
    card = fizzy("card", "show", item["ref"])
    comments = fizzy("comment", "list", "--card", item["ref"], "--all")
    texts = comments.map { |c| c.dig("body", "plain_text") }
    markers = [card["description"], *texts].map { |t| t.lines.last.strip }.grep(/\Awf:/)
    assert_equal ["wf:key #{key}", "wf:part 2", "wf:option 1", "wf:option 2"], markers, "each marker is its post's last line"
    part = comments.find { |c| c.dig("body", "plain_text").end_with?("wf:part 2") }
    assert_equal AWKWARD + long, [card["description_html"], part.dig("body", "html")].flat_map { |html| code(html) }.join
    assert_includes card["description"], AWKWARD, "and in plain text"
    assert_equal item, call(forward), "a second forward finds the card, its part and its exits"
    assert_equal comments.size, fizzy("comment", "list", "--card", item["ref"], "--all").size

    poll = { "protocol" => 2, "verb" => "poll", "hook" => hook, "items" => [{ "key" => key, "ref" => item["ref"], "kind" => "step", "posts" => true }] }
    assert_equal [1, 2], call(poll)["signals"].filter_map { |s| s["option"] }.sort
    sent = item["posts"]
    assert_equal [["item", "option 1", "option 2", "part 2"], sent], [sent.keys.sort, call(poll)["posts"][key]], "its posts read the same"
    assert_equal comments.size - 1, call(poll)["signals"].size, "the part is not reported"

    exit_one = comments.find { |c| c.dig("body", "plain_text").end_with?("wf:option 1") }
    edited = "<p>1. rework</p><p><code>wf:option 1</code></p>"
    fizzy("comment", "update", exit_one["id"], "--card", item["ref"], "--body", edited)
    assert_equal ["option 1"], changed(sent, call(poll)["posts"][key]), "an edited exit shows"
  ensure
    if item
      call({ "protocol" => 2, "verb" => "close", "hook" => hook, "item" => { "key" => key, "ref" => item["ref"] },
             "outcome" => { "kind" => "run_ended", "text" => "Closed by wf's smoke test." } })
    end
  end

  # Fizzy gives its posts back as they were sent, and only an edit changes what
  # it says of them (trust-and-step-hooks 17).
  def test_a_trust_request_is_reacted_to_and_an_edit_shows
    key = "smoke-#{SecureRandom.hex(3)}:3@example/app"
    hook = { "name" => "fizzy", "settings" => { "board" => @board } }
    title = %(wf smoke test: trust  <b>this</b> &amp; "that"?)
    literal = AWKWARD + (1..4000).map { |n| "line #{n} \u00a0 #{"x" * 40}\n" }.join
    item = { "kind" => "trust", "key" => key, "project" => "example/app", "title" => title, "choices" => [],
             "body" => [{ "text" => "Trust \"this\"? Safe to ignore; it closes itself." }, { "literal" => literal }],
             "react" => "React here\n\n👍 trust\n👎 decline" }
    forward = { "protocol" => 2, "verb" => "forward", "hook" => hook, "item" => item }
    forwarded = call(forward)
    number = forwarded["ref"]
    polled = { "key" => key, "ref" => number, "kind" => "trust", "react" => true }
    poll = -> { call({ "protocol" => 2, "verb" => "poll", "hook" => hook, "items" => [polled] }) }
    add = { "id" => "w-2", "body" => [{ "text" => "Also waiting:" }, { "literal" => AWKWARD }] }
    added = call({ "protocol" => 2, "verb" => "add", "hook" => hook, "item" => polled.slice("key", "ref"), "add" => add })
    sent = forwarded["posts"].merge(added["posts"])
    assert_equal ["item", "part 2", "react", "added w-2"], sent.keys
    assert_equal sent, poll.call["posts"][key], "said again, the same"
    assert_equal forwarded, call(forward), "found again"

    part, react = fizzy("comment", "list", "--card", number, "--all").first(2).map { |c| c["id"] }
    ["👍", "👎"].each { |content| fizzy("reaction", "create", "--card", number, "--comment", react, "--content", content) }
    fizzy("reaction", "create", "--card", number, "--comment", part, "--content", "👍")
    fizzy("comment", "create", "--card", number, "--body", "somebody's")
    %w[golden close reopen postpone].each { |verb| fizzy("card", verb, number) }
    said = poll.call
    assert_equal sent, said["posts"][key], "a reaction, a comment, closing or postponing is no edit"
    assert_equal %w[thumbs_down thumbs_up], said["signals"].filter_map { |s| s["kind"] if s["comment_id"] == react }.sort
    assert_equal [react], said["signals"].filter_map { |s| s["id"] if s["react"] }

    html = fizzy("comment", "show", part, "--card", number).dig("body", "html")
    fizzy("comment", "update", part, "--card", number, "--body", html.sub("<pre>", '<pre style="display:none">').delete("\n"))
    assert_equal ["part 2"], changed(sent, poll.call["posts"][key]), "hidden by its style alone"
    ["other", title].each { |t| fizzy("card", "update", number, "--title", t) }
    assert_equal ["item", "part 2"], changed(sent, poll.call["posts"][key]), "a title put back shows"
    _, err, st = capture("fizzy", "comment", "delete", react, "--card", number)
    assert st.success?, err
    refute_includes poll.call["posts"][key].keys, "react"
  ensure
    if number
      call({ "protocol" => 2, "verb" => "close", "hook" => hook, "item" => polled.slice("key", "ref"),
             "outcome" => { "kind" => "gone", "text" => "Closed by wf's smoke test." } })
    end
  end

  def changed(was, now) = was.keys.reject { |name| was[name] == now[name] }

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
