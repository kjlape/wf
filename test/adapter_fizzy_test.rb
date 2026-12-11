# frozen_string_literal: true

require "test_helper"
require "cgi"
require "open3"
require "json"
require "time"

# Inbox hooks 08 and 09: adapters/fizzy/wf-hook-fizzy, forward, poll and close, run as a
# process as wf runs it, against test/fixtures/fizzy-stub installed as
# `fizzy` first on PATH. No test reaches Fizzy.
class AdapterFizzyTest < Minitest::Test
  include WfTestHelpers

  ADAPTER = File.expand_path("../adapters/fizzy/wf-hook-fizzy", __dir__)
  STUB = File.expand_path("fixtures/fizzy-stub", __dir__)

  KEY = "r-3f2a:9@acme/storefront"
  BOARDS = [{ "id" => "b-other", "name" => "Other" }, { "id" => "b-inbox", "name" => "Inbox" }].freeze
  COLUMNS = [{ "id" => "maybe", "name" => "Maybe?", "pseudo" => true },
             { "id" => "c-asked", "name" => "Asked", "pseudo" => false }].freeze
  CARD = { "id" => "03card", "number" => 42, "title" => "Tabs or spaces for the config file?",
           "url" => "https://app.fizzy.example/123/cards/42" }.freeze

  QUESTION = {
    "key" => KEY, "project" => "acme/storefront", "run" => "r-3f2a", "seq" => 9,
    "workflow" => "fix", "step" => "build", "role" => "dev",
    "text" => "Tabs or spaces for the config file?\nThe repo mixes <both>.",
    "options" => [{ "label" => "Spaces", "description" => "matches the rest of the repo" },
                  { "label" => "Tabs", "description" => nil }],
    "asked_at" => "2026-12-10T10:41:07Z"
  }.freeze

  def request(verb, settings: { "board" => "Inbox" }, **fields)
    { "protocol" => 1, "verb" => verb, "hook" => { "name" => "fizzy", "settings" => settings } }
      .merge(fields.transform_keys(&:to_s))
  end

  def forward(settings: { "board" => "Inbox" }, question: QUESTION)
    request("forward", settings: settings, question: question)
  end

  def close_request
    request("close", item: { "key" => KEY, "ref" => "42" },
                     outcome: { "kind" => "answered_remote", "text" => "Answered via fizzy (owner@example.com): picked Spaces." })
  end

  def default_routes(cards: [])
    [{ "args" => %w[board list], "stdout" => BOARDS },
     { "args" => %w[column list], "stdout" => COLUMNS },
     { "args" => %w[card list], "stdout" => cards },
     { "args" => %w[card create], "stdout" => CARD },
     { "args" => %w[card column], "stdout" => CARD },
     { "args" => %w[card close], "stdout" => CARD },
     { "args" => %w[comment list], "stdout" => [] },
     { "args" => %w[comment create], "stdout" => { "id" => "c1" } }]
  end

  # The account the adapter runs as (fizzy identity show lists its user in
  # each Fizzy account), unless a test's own routes say otherwise.
  def user(email) = { "id" => "u-#{email[/\A[^@]+/]}", "name" => "Someone", "email_address" => email }
  LOGIN = { "args" => %w[identity show],
            "stdout" => { "accounts" => [{ "id" => "a0", "user" => { "id" => "u-elsewhere" } },
                                         { "id" => "a1", "user" => { "id" => "u-owner", "email_address" => "owner@example.com" } }] } }.freeze

  # Runs the adapter on req with the stub answering from routes; yields
  # [status, result (parsed), stderr, calls (each stub argv)].
  def run_adapter(req, routes = default_routes, locale: {})
    with_tmp do |dir|
      bin = File.join(dir, "bin")
      Dir.mkdir(bin)
      File.symlink(STUB, File.join(bin, "fizzy"))
      File.write(File.join(dir, "routes.json"), JSON.generate(routes + [LOGIN]))
      env = { "PATH" => "#{bin}:#{ENV.fetch("PATH")}", "FIZZY_STUB_LOG" => File.join(dir, "log"),
              "FIZZY_STUB_ROUTES" => File.join(dir, "routes.json") }.merge(locale)
      out, err, st = Open3.capture3(env, ADAPTER, stdin_data: JSON.generate(req))
      log = File.join(dir, "log")
      calls = File.exist?(log) ? File.readlines(log, encoding: "UTF-8").map { |l| JSON.parse(l) } : []
      return [st.exitstatus, JSON.parse(out.force_encoding("UTF-8")), err.force_encoding("UTF-8"), calls]
    end
  end

  def calls_of(calls, *verb) = calls.select { |c| c.first(verb.size) == verb }
  def sole(list)
    assert_equal 1, list.size, "expected exactly one: #{list.inspect}"
    list.first
  end

  def flag(call, name) = call[call.index(name) + 1]

  def test_forward_creates_a_card_on_the_board_with_the_question_and_the_key_marker
    status, result, err, calls = run_adapter(forward)
    assert_equal [0, ""], [status, err]
    assert_equal({ "ref" => "42", "url" => "https://app.fizzy.example/123/cards/42" }, result)

    create = sole(calls_of(calls, "card", "create"))
    assert_equal "b-inbox", flag(create, "--board")
    assert_equal "Tabs or spaces for the config file?", flag(create, "--title")
    body = flag(create, "--description_file")
    assert_equal "<p>Tabs or spaces for the config file?<br>The repo mixes &lt;both&gt;.</p>" \
                 "<p>run r-3f2a · acme/storefront · build · dev</p>" \
                 "<p>👍 the option you pick. To add a note, comment first, then 👍 the option. " \
                 "To answer in your own words, comment and 👍 your own comment.</p>" \
                 "<p><code>wf:key #{KEY}</code></p>", body, "GitHub's wording, the marker a visible code line"
    refute_includes body, "\n\n", "a blank line would end the raw HTML block the CLI passes through"
    assert(calls.all? { |c| c.include?("--quiet") }, "every call asks for raw JSON")
    assert_empty calls_of(calls, "card", "column"), "no column set, no move"
  end

  def test_forward_posts_one_comment_per_option_with_its_marker
    _, _, _, calls = run_adapter(forward)
    comments = calls_of(calls, "comment", "create")
    assert_equal [%w[--card 42]] * 2, comments.map { |c| ["--card", flag(c, "--card")] }
    assert_equal ["<p>1. Spaces — matches the rest of the repo</p><p><code>wf:option 1</code></p>",
                  "<p>2. Tabs</p><p><code>wf:option 2</code></p>"],
                 comments.map { |c| flag(c, "--body_file") }
    assert_operator calls.index(sole(calls_of(calls, "card", "create"))), :<, calls.index(comments.first)
  end

  def test_a_question_without_options_asks_for_a_comment_and_posts_none
    _, result, _, calls = run_adapter(forward(question: QUESTION.merge("options" => [])))
    assert_equal "42", result["ref"]
    body = flag(sole(calls_of(calls, "card", "create")), "--description_file")
    assert_includes body, "<p>run r-3f2a · acme/storefront · build · dev</p><p>Comment to answer.</p>"
    refute_includes body, "👍"
    assert_empty calls_of(calls, "comment", "create")
  end

  def test_the_title_is_the_first_line_cut_at_80
    long = "#{"word " * 30}\nsecond line"
    _, _, _, calls = run_adapter(forward(question: QUESTION.merge("text" => long)))
    title = flag(sole(calls_of(calls, "card", "create")), "--title")
    assert_equal 80, title.length
    assert title.end_with?("…")
  end

  # Fizzy documents no limit; one command-line argument holds at most 128 KiB.
  def test_over_long_text_is_cut_and_keeps_its_marker
    ["x" * 262_144, "👍" * 65_536, "<a> & 'b'\n" * 26_000].each do |long|
      options = [{ "label" => "Spaces", "description" => long }, { "label" => long, "description" => nil }]
      status, result, _, calls = run_adapter(forward(question: QUESTION.merge("text" => long, "options" => options)))
      assert_equal [0, "42"], [status, result["ref"]]
      close = close_request.merge("outcome" => { "kind" => "answered_remote", "text" => long })
      status, result, _, closed = run_adapter(close)
      assert_equal [0, {}], [status, result]

      bodies = [flag(sole(calls_of(calls, "card", "create")), "--description_file")] +
               (calls_of(calls, "comment", "create") + calls_of(closed, "comment", "create")).map { |c| flag(c, "--body_file") }
      assert_equal ["wf:key #{KEY}", "wf:option 1", "wf:option 2", "wf:closed"],
                   bodies.map { |b| b[%r{…</p>(?:<p>.*)?<p><code>(.*?)</code></p>\z}, 1] }
      bodies.each do |b|
        assert_operator b.bytesize, :<, 131_072
        assert_operator b.bytesize, :>, 130_000
        refute_match(/&(?!(?:amp|lt|gt|quot|#39);)|<(?!\/?(?:p|code|br)>)/, b, "no entity or tag is cut in two")
      end
      assert_includes bodies[0], "…</p><p>run r-3f2a · acme/storefront · build · dev</p><p>👍 the option"
    end
  end

  def test_the_title_is_the_first_non_empty_line_and_an_empty_description_is_dropped
    question = QUESTION.merge("text" => "\n  \nTabs or spaces?\nmore",
                              "options" => [{ "label" => "Spaces", "description" => "" }])
    _, _, _, calls = run_adapter(forward(question: question))
    assert_equal "Tabs or spaces?", flag(sole(calls_of(calls, "card", "create")), "--title")
    assert_equal "<p>1. Spaces</p><p><code>wf:option 1</code></p>", flag(sole(calls_of(calls, "comment", "create")), "--body_file")
  end

  def test_forward_moves_the_card_into_the_column_by_name_or_id
    %w[Asked c-asked].each do |column|
      _, _, _, calls = run_adapter(forward(settings: { "board" => "Inbox", "column" => column }))
      assert_equal %w[--board b-inbox], sole(calls_of(calls, "column", "list")).values_at(2, 3)
      move = sole(calls_of(calls, "card", "column"))
      assert_equal %w[42 c-asked], [move[2], flag(move, "--column")]
      assert_operator calls.index(move), :<, calls.index(calls_of(calls, "comment", "create").first)
    end
  end

  def test_the_board_is_found_by_id_too
    _, _, _, calls = run_adapter(forward(settings: { "board" => "b-inbox" }))
    assert_equal "b-inbox", flag(sole(calls_of(calls, "card", "create")), "--board")
  end

  def test_an_existing_card_with_the_key_marker_is_returned_and_nothing_created
    cards = [{ "number" => 7, "creator" => user("owner@example.com"), "description" => "wf:key #{KEY}0", "url" => "https://x/7" },
             { "number" => 41, "creator" => user("owner@example.com"), "description" => "Question\nwf:key #{KEY}", "url" => "https://app.fizzy.example/123/cards/41" }]
    options = [1, 2].map { |n| { "id" => "o#{n}", "creator" => user("owner@example.com"), "body" => { "plain_text" => "#{n}. x\nwf:option #{n}" } } }
    routes = [{ "args" => %w[comment list], "stdout" => options }] + default_routes(cards: cards)
    status, result, _, calls = run_adapter(forward, routes)
    assert_equal [0, { "ref" => "41", "url" => "https://app.fizzy.example/123/cards/41" }], [status, result]
    list = sole(calls_of(calls, "card", "list"))
    assert_equal ["b-inbox", "all"], [flag(list, "--board"), flag(list, "--indexed-by")]
    assert_includes list, "--all"
    assert_empty calls_of(calls, "card", "create") + calls_of(calls, "comment", "create") + calls_of(calls, "card", "column")
  end

  def test_forward_of_an_existing_card_posts_only_its_missing_option_comments
    cards = [{ "number" => 41, "creator" => user("owner@example.com"), "description" => "wf:key #{KEY}", "url" => "https://app.fizzy.example/123/cards/41" }]
    comments = [{ "id" => "o2", "creator" => user("owner@example.com"), "body" => { "plain_text" => "2. Tabs\nwf:option 2" } },
                { "id" => "o9", "creator" => user("owner@example.com"), "body" => { "plain_text" => "see wf:option 12 and wf:option 1x" } }]
    routes = [{ "args" => %w[comment list], "stdout" => comments }] + default_routes(cards: cards)
    status, result, _, calls = run_adapter(forward, routes)
    assert_equal [0, "41"], [status, result["ref"]]
    assert_includes sole(calls_of(calls, "comment", "list")), "--all"
    assert_equal "41", flag(sole(calls_of(calls, "comment", "list")), "--card")
    posted = sole(calls_of(calls, "comment", "create"))
    assert_equal ["41", "<p>1. Spaces — matches the rest of the repo</p><p><code>wf:option 1</code></p>"],
                 [flag(posted, "--card"), flag(posted, "--body_file")]
    assert_empty calls_of(calls, "card", "create")
  end

  # Fizzy's "all" is the open cards only: closed ones, and those it put in
  # Not Now, are lists of their own.
  def test_a_closed_or_postponed_card_with_the_key_marker_is_found_too
    card = { "number" => 41, "creator" => user("owner@example.com"), "description" => "wf:key #{KEY}", "url" => "https://app.fizzy.example/123/cards/41" }
    %w[closed not_now].each do |index|
      found = { "args" => ["card", "list", "--board", "b-inbox", "--indexed-by", index], "stdout" => [card] }
      status, result, _, calls = run_adapter(forward, [found] + default_routes)
      assert_equal [0, "41"], [status, result["ref"]], index
      assert_empty calls_of(calls, "card", "create"), index
    end
  end

  def test_a_new_card_needs_no_comment_list
    _, _, _, calls = run_adapter(forward)
    assert_empty calls_of(calls, "comment", "list")
  end

  def test_an_unknown_board_or_column_is_an_error_and_creates_nothing
    status, result, _, calls = run_adapter(forward(settings: { "board" => "Nope" }))
    assert_equal [0, { "error" => %(no board "Nope" on fizzy) }], [status, result]
    assert_empty calls_of(calls, "card", "create")

    status, result, _, calls = run_adapter(forward(settings: { "board" => "Inbox", "column" => "Later" }))
    assert_equal [0, { "error" => %(no column "Later" on board "Inbox") }], [status, result]
    assert_empty calls_of(calls, "card", "create")
  end

  def test_a_missing_board_setting_is_an_error
    status, result, _, calls = run_adapter(forward(settings: {}))
    assert_equal [0, { "error" => %(no board in [hooks.fizzy]: set board = "<name or id>") }], [status, result]
    assert_empty calls
  end

  def test_a_failing_fizzy_is_an_error_with_what_it_said
    routes = [{ "args" => %w[board list], "exit" => 3, "stderr" => "Error: not authenticated" }]
    status, result, err, = run_adapter(forward, routes)
    assert_equal 1, status
    assert_equal({ "error" => "fizzy: exit 3: Error: not authenticated" }, result)
    assert_includes err, "not authenticated"
  end

  # The real CLI gives its reason as JSON on stdout, and nothing on stderr.
  def test_a_failing_fizzys_reason_is_read_from_its_stdout
    { %({\n  "code": "auth",\n  "error": "not authenticated\\nmore",\n  "hint": "log in",\n  "ok": false\n}) => ": not authenticated",
      { "error" => " größer " } => ": größer", { "error" => "" } => "", { "error" => nil } => "", [] => "", "{}" => "",
      "null" => "", "oops" => "", "" => "" }.each do |out, reason|
      status, result, err, = run_adapter(forward, [{ "args" => [], "exit" => 3, "stdout" => out }], locale: C_LOCALE)
      assert_equal [1, { "error" => "fizzy: exit 3#{reason}" }, "fizzy: exit 3#{reason}\n"], [status, result, err], out.inspect
    end
    _, result, = run_adapter(forward, [{ "args" => [], "exit" => 3, "stdout" => { "error" => "said" }, "stderr" => "noise" }])
    assert_equal "fizzy: exit 3: said", result["error"]
  end

  def test_close_comments_with_the_closed_marker_then_closes_the_card
    status, result, _, calls = run_adapter(close_request)
    assert_equal [0, {}], [status, result]
    comment = sole(calls_of(calls, "comment", "create"))
    assert_equal "42", flag(comment, "--card")
    assert_equal "<p>Answered via fizzy (owner@example.com): picked Spaces.</p><p><code>wf:closed</code></p>",
                 flag(comment, "--body_file")
    close = sole(calls_of(calls, "card", "close"))
    assert_equal "42", close[2]
    assert_operator calls.index(comment), :<, calls.index(close)
  end

  def test_a_retried_close_does_not_post_a_second_closed_comment
    routes = default_routes.map do |r|
      next r unless r["args"] == %w[comment list]

      r.merge("stdout" => [{ "id" => "c9", "creator" => user("owner@example.com"), "body" => { "plain_text" => "Answered.\nwf:closed" } }])
    end
    _, result, _, calls = run_adapter(close_request, routes)
    assert_equal({}, result)
    assert_empty calls_of(calls, "comment", "create")
    assert_equal 1, calls_of(calls, "card", "close").size
  end

  # poll (inbox hooks 09)

  CARD_URL = "https://app.fizzy.example/123/cards/42"

  def comment(id, text, by: "owner@example.com", at: "2026-12-10T10:41:09.123Z")
    { "id" => id, "created_at" => at, "body" => { "plain_text" => text, "html" => "<p>#{text}</p>" },
      "creator" => user(by), "url" => "#{CARD_URL}/comments/#{id}" }
  end

  def reaction(content, by: "owner@example.com") = { "id" => "r-#{content}", "content" => content, "reacter" => user(by) }

  def poll_request(items = [{ "key" => KEY, "ref" => "42" }]) = request("poll", items: items)

  COMMENTS = [
    { "id" => "o1", "text" => "1. Spaces — matches the rest of the repo\nwf:option 1" },
    { "id" => "o2", "text" => "2. Tabs\nwf:option 2" },
    { "id" => "n1", "text" => "and fix .editorconfig while you are there" },
    { "id" => "x1", "text" => "Answered.\nwf:closed" }
  ].freeze

  def poll_routes(reactions = {}, comments: COMMENTS.map { |c| comment(c["id"], c["text"]) })
    reactions.map { |id, list| { "args" => ["reaction", "list", "--card", "42", "--comment", id], "stdout" => list } } +
      [{ "args" => %w[comment list --card 42], "stdout" => comments },
       { "args" => %w[reaction list], "stdout" => [] }]
  end

  def test_poll_with_no_items_reports_nothing_and_calls_nothing
    status, result, _, calls = run_adapter(poll_request([]), [])
    assert_equal [0, { "signals" => [] }, []], [status, result, calls]
  end

  def test_poll_reports_every_comment_but_the_closing_one_with_its_option
    status, result, err, calls = run_adapter(poll_request, poll_routes)
    assert_equal [0, ""], [status, err]
    comments = result["signals"].select { |s| s["kind"] == "comment" }
    assert_equal({ "key" => KEY, "kind" => "comment", "id" => "o1", "author" => "owner@example.com",
                   "text" => "1. Spaces — matches the rest of the repo\nwf:option 1", "at" => "2026-12-10T10:41:09.123Z",
                   "url" => "#{CARD_URL}/comments/o1", "option" => 1 }, comments.first)
    assert_equal [%w[o1 1], %w[o2 2], ["n1", nil]], comments.map { |c| [c["id"], c["option"]&.to_s] }
    assert_equal [], result["signals"] - comments, "no reactions, no thumbs_up"
    assert_includes sole(calls_of(calls, "comment", "list")), "--all"
    assert_equal %w[o1 o2 n1], calls_of(calls, "reaction", "list").map { |c| flag(c, "--comment") },
                 "the closing comment's reactions are not read"
  end

  def test_an_option_comment_posted_from_the_owners_own_account_is_still_an_option
    comments = [comment("o1", "1. Spaces\nwf:option 1", by: "owner@example.com"),
                comment("n1", "my own answer", by: "owner@example.com")]
    _, result, = run_adapter(poll_request, poll_routes(comments: comments))
    assert_equal [1, nil], result["signals"].map { |s| s["option"] }
  end

  def test_a_thumbs_up_on_a_comment_is_reported_with_who_and_the_polls_time
    before = Time.now.utc
    _, result, = run_adapter(poll_request, poll_routes({ "o1" => [reaction("👍"), reaction("🎉")] }))
    after = Time.now.utc
    thumb = sole(result["signals"].select { |s| s["kind"] == "thumbs_up" })
    at = thumb.delete("at")
    assert_equal({ "key" => KEY, "kind" => "thumbs_up", "comment_id" => "o1", "by" => "owner@example.com",
                   "at_is_poll_time" => true }, thumb)
    assert_match(/\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ\z/, at)
    assert_includes (before.to_i..after.to_i), Time.iso8601(at).to_i
  end

  def test_only_a_thumbs_up_counts_as_one
    yes = ["👍", "👍🏻", "👍🏼", "👍🏽", "👍🏾", "👍🏿", "+1", ":+1:", " 👍 ", "\t+1\n",
           "👍\u{FE0F}", "👍🏽\u{FE0F}"]
    no = ["🎉", "👎", "👍👍", "👍\u{FE0F}\u{FE0F}", "\u{FE0F}👍", "👍\u{FE0F}🏽", "👍 nice", "+1!", "+2", "1", "thumbs up", "", ":thumbsup:"]
    reactions = (yes + no).each_with_index.map { |content, i| reaction(content, by: "u#{i}@example.com") }
    _, result, = run_adapter(poll_request, poll_routes({ "n1" => reactions }))
    thumbs = result["signals"].select { |s| s["kind"] == "thumbs_up" }
    assert_equal yes.size.times.map { |i| "u#{i}@example.com" }, thumbs.map { |t| t["by"] }
    assert(thumbs.all? { |t| t["comment_id"] == "n1" })
  end

  def test_poll_reports_each_items_signals_under_its_own_key
    other = "r-77c0:4@example/app"
    routes = [{ "args" => %w[comment list --card 43], "stdout" => [comment("p9", "hello", by: "dev@example.com")] },
              { "args" => %w[reaction list --card 43 --comment p9], "stdout" => [reaction("👍", by: "dev@example.com")] }] +
             poll_routes
    _, result, = run_adapter(poll_request([{ "key" => KEY, "ref" => "42" }, { "key" => other, "ref" => "43" }]), routes)
    mine = result["signals"].select { |s| s["key"] == other }
    assert_equal [%w[comment p9 dev@example.com], ["thumbs_up", "p9", "dev@example.com"]],
                 mine.map { |s| [s["kind"], s["id"] || s["comment_id"], s["author"] || s["by"]] }
    assert_equal 3, (result["signals"] - mine).size
  end

  # Fizzy's System user comments on every move of a card and has no email
  # address: its comments are from nobody.
  def test_a_system_comment_is_from_nobody
    _, result, = run_adapter(poll_request, poll_routes(comments: [comment("s1", "Moved to Asked", by: "")]))
    assert_equal [nil], result["signals"].map { |s| s.fetch("author") }
  end

  # Anyone may write a marker; only the adapter's own account's counts, and
  # only as the last line, so no text wf quotes is taken for one.
  def test_a_strangers_markers_make_ordinary_comments
    comments = [comment("f1", "Agreed\nwf:option 2", by: "mallory@example.com"),
                comment("f2", "not so\nwf:closed", by: "mallory@example.com")]
    status, result, _, calls = run_adapter(poll_request, poll_routes({ "f1" => [reaction("👍")] }, comments: comments))
    assert_equal 0, status
    assert_equal [["f1", nil], ["f2", nil]], result["signals"].select { |s| s["kind"] == "comment" }.map { |s| s.values_at("id", "option") }
    assert_equal ["f1"], result["signals"].filter_map { |s| s["comment_id"] }
    assert_equal 1, calls_of(calls, "identity", "show").size
  end

  def test_only_the_last_line_is_a_marker
    comments = [comment("o1", "1. x\nwf:option 2\nwf:closed\n\nwf:option 1\n \n"), comment("n1", "take wf:option 2"),
                comment("n2", "wf:option 2\nthat one"), comment("n3", "what is wf:closed")]
    _, result, = run_adapter(poll_request, poll_routes(comments: comments))
    assert_equal [["o1", 1], ["n1", nil], ["n2", nil], ["n3", nil]], result["signals"].map { |s| s.values_at("id", "option") }
  end

  def test_a_card_a_stranger_opened_with_the_key_marker_is_not_adopted
    [{ "creator" => user("mallory@example.com"), "description" => "x\nwf:key #{KEY}" },
     { "creator" => user("owner@example.com"), "description" => "why wf:key #{KEY}\nwf:key r-1:1@acme/storefront" }].each do |card|
      _, result, _, calls = run_adapter(forward, default_routes(cards: [{ "number" => 7, "url" => "https://x/7" }.merge(card)]))
      assert_equal "42", result["ref"]
      assert_equal 1, calls_of(calls, "card", "create").size
    end
  end

  def test_a_strangers_markers_stand_in_for_none_of_wfs_comments
    forged = [comment("o1", "1. Spaces\nwf:option 1"), comment("f2", "2. Tabs\nwf:option 2", by: "mallory@example.com"),
              comment("f3", "wf:closed", by: "mallory@example.com")]
    routes = [{ "args" => %w[comment list], "stdout" => forged }] +
             default_routes(cards: [CARD.merge("creator" => user("owner@example.com"), "description" => "x\nwf:key #{KEY}")])
    _, _, _, calls = run_adapter(forward, routes)
    assert_equal ["<p>2. Tabs</p><p><code>wf:option 2</code></p>"], calls_of(calls, "comment", "create").map { |c| flag(c, "--body_file") }
    _, _, _, calls = run_adapter(close_request, routes)
    assert_includes flag(sole(calls_of(calls, "comment", "create")), "--body_file"), "wf:closed"
  end

  # Fizzy answers 404 (the CLI exits 2, its reason on stdout) for a deleted
  # card and for one the login can't see alike: gone only when the card itself
  # is the 404 and the login still reads the configured board.
  NOT_FOUND = { "exit" => 2, "stdout" => <<~JSON }.freeze
    {
      "code": "not_found",
      "error": "Resource not found: https://app.fizzy.example/123/cards/42",
      "ok": false
    }
  JSON
  NOT_FOUND_SAID = "fizzy: exit 2: Resource not found: https://app.fizzy.example/123/cards/42"

  def gone_routes(board: { "stdout" => BOARDS }, card: NOT_FOUND)
    [{ "args" => %w[comment list --card 42], **NOT_FOUND }, { "args" => %w[card show 42], **card },
     { "args" => %w[card close 42], **NOT_FOUND }, { "args" => %w[board list], **board }]
  end

  def test_a_deleted_card_is_gone_and_the_others_are_reported
    routes = gone_routes + [{ "args" => %w[comment list --card 43], "stdout" => [comment("p9", "hello")] },
                            { "args" => %w[reaction list], "stdout" => [] }]
    status, result, err, calls = run_adapter(poll_request([{ "key" => KEY, "ref" => "42" }, { "key" => "r-1:1@x", "ref" => "43" }]), routes)
    assert_equal [0, "", [KEY], ["p9"]], [status, err, result["gone"], result["signals"].map { |s| s["id"] }]
    refute result.key?("errors")
    assert_empty calls_of(calls, "card", "show", "43")

    status, result, = run_adapter(close_request, routes)
    assert_equal [0, { "gone" => true }], [status, result]
  end

  # Deleted between the reading of its comments and the closing.
  def test_a_card_deleted_while_closing_is_gone
    routes = [{ "args" => %w[comment list --card 42], "stdout" => [] }, { "args" => %w[comment create], "stdout" => {} }] + gone_routes
    status, result, = run_adapter(close_request, routes)
    assert_equal [0, { "gone" => true }], [status, result]
  end

  def test_a_missing_card_is_an_error_unless_it_is_a_404_and_its_board_reads
    { gone_routes(board: { "stdout" => BOARDS.first(1) }) => "the board is out of reach too",
      gone_routes(board: NOT_FOUND) => "the account is",
      gone_routes(board: { "exit" => 6, "stderr" => "Error: no network" }) => "the board can't be read",
      gone_routes(board: { "stdout" => "<html>" }) => "the boards are no JSON",
      gone_routes(card: { "stdout" => CARD }) => "the card is there",
      gone_routes(card: { "exit" => 7, "stderr" => "Error: 502" }) => "the card can't be read",
      gone_routes(card: { "exit" => 4 }) => "the card is refused" }.each do |routes, why|
      status, result, = run_adapter(poll_request, routes)
      assert_equal [0, { "signals" => [], "errors" => { KEY => "42: #{NOT_FOUND_SAID}" } }], [status, result], why
      status, result, = run_adapter(close_request, routes)
      assert_equal [1, { "error" => NOT_FOUND_SAID }], [status, result], why
    end
    status, result, = run_adapter(request("poll", settings: {}, items: [{ "key" => KEY, "ref" => "42" }]), gone_routes)
    assert_equal [0, [KEY]], [status, result["errors"].keys], "no board is configured"
  end

  def test_several_missing_cards_read_the_board_once
    routes = [{ "args" => %w[comment list], **NOT_FOUND }, { "args" => %w[card show], **NOT_FOUND }] + gone_routes
    _, result, _, calls = run_adapter(poll_request([{ "key" => KEY, "ref" => "42" }, { "key" => "r-1:1@x", "ref" => "43" }]), routes)
    assert_equal [KEY, "r-1:1@x"], result["gone"]
    assert_equal 1, calls_of(calls, "board", "list").size
  end

  def test_a_card_that_cannot_be_read_is_an_error_naming_it_and_the_others_are_reported
    routes = [{ "args" => %w[comment list --card 43], "exit" => 1, "stderr" => "Error: Not Found" },
              { "args" => %w[comment list --card 44], "stdout" => "<html>" }] + poll_routes
    items = { "r-1:1@x" => "43", KEY => "42", "r-2:1@x" => "44" }.map { |key, ref| { "key" => key, "ref" => ref } }
    status, result, err, = run_adapter(poll_request(items), routes)
    assert_equal [0, ""], [status, err]
    assert_equal [KEY], result["signals"].map { |s| s["key"] }.uniq
    assert_equal({ "r-1:1@x" => "43: fizzy: exit 1: Error: Not Found", "r-2:1@x" => "44: fizzy: not JSON: <html>" }, result["errors"])
    refute result.key?("gone")
  end

  def test_a_poll_without_a_login_or_fizzy_fails_whole
    routes = [{ "args" => %w[identity show], "exit" => 3, "stderr" => "Error: not authenticated" }] + poll_routes
    status, result, = run_adapter(poll_request, routes)
    assert_equal [1, { "error" => "fizzy: exit 3: Error: not authenticated" }], [status, result]

    with_tmp do |dir|
      out, _, st = Open3.capture3({ "PATH" => dir }, RbConfig.ruby, ADAPTER, stdin_data: JSON.generate(poll_request))
      assert_equal [1, { "error" => "fizzy: not found" }], [st.exitstatus, JSON.parse(out)]
    end
  end

  # Version 2: a step (trust-and-step-hooks 06).

  STEP_KEY = "r-3f2a:14@acme/storefront"
  STEP = { "kind" => "step", "key" => STEP_KEY, "project" => "acme/storefront",
           "title" => "Is the plan right? (acme/storefront)",
           "body" => [{ "text" => "Is the plan right?\nrun r-3f2a <plan>" }, { "literal" => "Fix the login" }, { "text" => "👍 an exit." }],
           "choices" => [{ "label" => "approve" }, { "label" => "rework" }] }.freeze
  STEP_MARKER = "<p><code>wf:key #{STEP_KEY}</code></p>"

  def v2(verb, **fields) = request(verb, **fields).merge("protocol" => 2)
  def forward_step(**fields) = v2("forward", item: STEP.merge(fields.transform_keys(&:to_s)))

  def step_card(description, number = 41)
    { "number" => number, "creator" => user("owner@example.com"), "description" => description,
      "url" => "https://app.fizzy.example/123/cards/#{number}" }
  end

  # What Fizzy gives as the plain text of each post of a forward, the card's first.
  def posts_of(req)
    _, _, _, calls = run_adapter(req)
    html = [flag(sole(calls_of(calls, "card", "create")), "--description_file"), *calls_of(calls, "comment", "create").map { |c| flag(c, "--body_file") }]
    html.map { |h| CGI.unescapeHTML(h.gsub("</p>", "\n\n").gsub("<br>", "\n").gsub(/<[^>]*>/, "")).strip }
  end

  # A step's forward, its card and comments read back as they were posted.
  def run_step(req, **opts)
    _, _, _, calls = run_adapter(req)
    title = flag(sole(calls_of(calls, "card", "create")), "--title")
    card, *rest = whole(req)
    run_adapter(req, reading(card_of(card, title: title), comments_of(*rest)), **opts)
  end

  # The marker each posted comment ends with, in order.
  def markers_posted(calls) = calls_of(calls, "comment", "create").map { |c| flag(c, "--body_file")[%r{<p><code>(wf:[^<]*)</code></p>\z}, 1] }

  def test_a_step_opens_a_card_with_a_comment_per_exit
    status, result, err, calls = run_step(forward_step.tap { |r| r["hook"]["settings"] = { "board" => "Inbox", "column" => "Asked" } })
    assert_equal [0, "", "42", "https://app.fizzy.example/123/cards/42"], [status, err, result["ref"], result["url"]]
    assert_equal ["item", "option 1", "option 2"], result["posts"]&.keys
    assert_equal 3, result["posts"].values.grep(/\A\h{64}\z/).uniq.size
    create = sole(calls_of(calls, "card", "create"))
    assert_equal ["b-inbox", "Is the plan right? (acme/storefront)"], [flag(create, "--board"), flag(create, "--title")]
    assert_equal "<p>Is the plan right?<br>run r-3f2a &lt;plan&gt;</p><pre>Fix the login<br></pre><p>👍 an exit.</p>#{STEP_MARKER}",
                 flag(create, "--description_file"), "wf's words alone, and the key"
    assert_equal "c-asked", flag(sole(calls_of(calls, "card", "column")), "--column")
    assert_equal ["<p>1. approve</p><p><code>wf:option 1</code></p>", "<p>2. rework</p><p><code>wf:option 2</code></p>"],
                 calls_of(calls, "comment", "create").map { |c| flag(c, "--body_file") }
  end

  def test_a_steps_title_alone_is_cut
    _, _, _, calls = run_adapter(forward_step(title: "word " * 30))
    assert_equal 80, flag(sole(calls_of(calls, "card", "create")), "--title").length
  end

  def test_a_question_is_forwarded_as_before
    _, result, _, calls = run_adapter(forward)
    assert_equal "42", result["ref"]
    assert_equal [%w[board list], %w[card list], %w[card list], %w[card list], %w[card create],
                  %w[comment create], %w[comment create]], calls.map { |c| c.first(2) }
    cards = [CARD.merge("number" => 41, "creator" => user("owner@example.com"), "description" => "x\nwf:key #{KEY}")]
    _, result, _, calls = run_adapter(forward, default_routes(cards: cards))
    assert_equal "41", result["ref"]
    assert_equal [%w[board list], %w[card list], %w[identity show], %w[comment list], %w[comment create], %w[comment create]],
                 calls.map { |c| c.first(2) }
  end

  LONG = (1..6000).map { |n| format("%05d <b> & 'some' code\n", n) }.join.freeze

  # What a rendered literal says: what Fizzy shows, read back from its HTML.
  def literals(html) = html.scan(%r{<pre>(.*?)</pre>}m).map { |(pre)| CGI.unescapeHTML(pre.gsub("<br>", "\n")) }

  def test_a_long_step_continues_in_comments_before_its_exits
    status, result, err, calls = run_step(forward_step(body: [{ "text" => "Is it right?" }, { "literal" => LONG }, { "text" => "👍 an exit." }]))
    assert_equal [0, "", "42"], [status, err, result["ref"]]
    assert_equal ["wf:part 2", "wf:part 3", "wf:option 1", "wf:option 2"], markers_posted(calls)
    item = flag(sole(calls_of(calls, "card", "create")), "--description_file")
    parts = calls_of(calls, "comment", "create").first(2).map { |c| flag(c, "--body_file") }
    assert item.end_with?("</pre><p>Continues in the next 2 comments.</p>#{STEP_MARKER}")
    assert_equal ["<p>Part 2 of 3</p>", "<p>Part 3 of 3</p>"], parts.map { |p| p[%r{\A<p>.*?</p>}] }
    assert_equal LONG, [item, *parts].flat_map { |p| literals(p) }.join
    [item, *parts].each do |p|
      assert_operator p.bytesize, :<=, 131_071, "one command-line argument"
      refute_includes p, "…"
    end
  end

  # A text's blanks must not hide that it is too long for one post.
  def test_a_long_text_is_never_cut_short
    text = "start#{"\n" * 100_000}end"
    _, result, _, calls = run_step(forward_step(body: [{ "text" => text }]))
    posts = [flag(sole(calls_of(calls, "card", "create")), "--description_file"), *calls_of(calls, "comment", "create").map { |c| flag(c, "--body_file") }]
    assert_equal "42", result["ref"]
    assert(posts.any? { |p| p.include?("end</p>") })
    refute(posts.any? { |p| p.include?("…") })
  end

  def test_a_step_of_more_than_ten_posts_is_too_long_and_posts_nothing
    status, result, _, calls = run_adapter(forward_step(body: [{ "literal" => LONG * 5 }]))
    assert_equal [0, { "too_long" => true }, []], [status, result, calls]
  end

  def test_a_forward_cut_short_posts_only_the_missing_parts_and_exits
    req = forward_step(body: [{ "literal" => LONG }])
    card, *rest = whole(req)
    all = comments_of(*rest)
    have = [all[1], comment("f2", "wf:part 2", by: "mallory@example.com"), all[2]]
    status, result, _, calls = run_adapter(req, reading(card_of(card, title: STEP["title"]), all, before: have))
    assert_equal [0, "42", %w[]], [status, result["ref"], calls_of(calls, "card", "create")]
    assert_equal ["item", "option 1", "option 2", "part 2", "part 3"], result["posts"]&.keys&.sort
    assert_equal ["wf:part 2", "wf:option 2"], markers_posted(calls)
    assert_equal %w[42 42], calls_of(calls, "comment", "create").map { |c| flag(c, "--card") }

    # A part that can't be posted: no exit is.
    routes = [{ "args" => %w[comment create], "exit" => 1, "stderr" => "Error: 502" }] + default_routes
    status, result, _, calls = run_adapter(req, routes)
    assert_equal [1, ["wf:part 2"]], [status, markers_posted(calls)]
    assert_equal({ "error" => "fizzy: exit 1: Error: 502", "ref" => "42", "url" => "https://app.fizzy.example/123/cards/42" }, result)
  end

  def test_a_card_that_could_not_be_moved_to_its_column_is_named
    routes = [{ "args" => %w[card column], "exit" => 1, "stderr" => "Error: 502" }] + default_routes
    status, result, = run_adapter(forward(settings: { "board" => "Inbox", "column" => "Asked" }), routes)
    assert_equal [1, "42"], [status, result["ref"]]
  end

  # The key's card may be another form of the step: a short one posted as too
  # long, or one somebody edited. It gets nothing of this one.
  def test_a_card_that_says_something_else_is_not_completed
    whole = forward_step(body: [{ "literal" => LONG }])
    short = forward_step(body: [{ "text" => "This is too long to show here." }], choices: [])
    other = { "error" => "card 41 is already there for this, but says something else", "ref" => "41", "url" => "https://app.fizzy.example/123/cards/41" }
    posts = [whole, short].to_h { |r| [r, posts_of(r)] }
    card, *comments = posts[whole]
    { "the short one" => [whole, posts[short]], "the whole one" => [short, posts[whole]],
      "an edited card" => [whole, [card.sub("00003 <b>", "00003 <i>"), *comments]],
      "an edited part" => [whole, [card, comments.first.sub("some", "none")]],
      "an edited exit" => [whole, [card, "1. rework\n\nwf:option 1"]] }.each do |what, (req, (description, *rest))|
      have = rest.map.with_index { |text, i| comment("c#{i}", text) }
      routes = [{ "args" => %w[comment list], "stdout" => have }] + default_routes(cards: [step_card(description)])
      status, result, _, calls = run_adapter(req, routes)
      assert_equal [0, other, []], [status, result, markers_posted(calls)], what
    end
  end

  # Fizzy keeps a <pre> as it is, read from real Fizzy; what ends one early is
  # a blank line (its CLI reads the rest as Markdown), so every line end is a
  # <br>. The last <br> puts the marker on a line of its own in plain_text.
  def test_a_literal_keeps_its_lines_and_spaces_and_its_html_is_escaped
    literal = "\n\n  lead\n\n\n\tx  y\n</code></pre><p><code>wf:closed</code></p>\n<script>@owner &lt; https://example.com\n```\n# h\nwf:option 1"
    _, _, _, calls = run_adapter(forward_step(body: [{ "literal" => literal }]))
    body = flag(sole(calls_of(calls, "card", "create")), "--description_file")
    assert_equal "<pre><br><br>  lead<br><br><br>\tx  y<br>&lt;/code&gt;&lt;/pre&gt;&lt;p&gt;&lt;code&gt;wf:closed&lt;/code&gt;&lt;/p&gt;<br>" \
                 "&lt;script&gt;@owner &amp;lt; https://example.com<br>```<br># h<br>wf:option 1<br></pre>#{STEP_MARKER}", body
    refute_match(/[\r\n]/, body, "a line end in it would let the CLI read Markdown")

    { "a\n" => "a<br>", "" => "<br>", "a\r\n\rb" => "a<br><br>b<br>", "a\0b" => "a␀b<br>", "Größe 👍" => "Größe 👍<br>" }.each do |said, html|
      _, _, err, calls = run_step(forward_step(body: [{ "literal" => said }, { "text" => said }]), locale: C_LOCALE)
      assert_equal "", err
      body = flag(sole(calls_of(calls, "card", "create")), "--description_file")
      assert_equal "<pre>#{html}</pre><p>#{html.delete_suffix("<br>")}</p>#{STEP_MARKER}", body
    end
  end

  def test_a_steps_part_comments_are_not_reported
    comments = [comment("p2", "Part 2 of 2\n\nwf:option 2\nwf:part 2"), comment("o1", "1. approve\n\nwf:option 1"),
                comment("f1", "x\nwf:part 2", by: "mallory@example.com"), comment("n1", "see wf:part 2"), comment("x1", "Answered.\nwf:closed")]
    items = [{ "key" => STEP_KEY, "ref" => "42", "kind" => "step" }]
    status, result, _, calls = run_adapter(v2("poll", items: items), poll_routes({ "o1" => [reaction("👍")] }, comments: comments))
    assert_equal 0, status
    assert_equal [["o1", 1], ["f1", nil], ["n1", nil]],
                 result["signals"].select { |s| s["kind"] == "comment" }.map { |s| s.values_at("id", "option") }
    assert_equal ["o1"], result["signals"].filter_map { |s| s["comment_id"] }
    assert_equal %w[o1 f1 n1], calls_of(calls, "reaction", "list").map { |c| flag(c, "--comment") }

    _, result, = run_adapter(poll_request, poll_routes(comments: [comment("n1", "wf:part 2")]))
    assert_equal ["n1"], result["signals"].map { |s| s["id"] }, "version 1 has no parts"
  end

  # What a 👍 on an exit would answer must be what was sent (PROTOCOL.md, posts).
  def test_a_step_that_does_not_read_as_it_was_sent_is_not_out
    card, *rest = whole(forward_step)
    good = comments_of(*rest)
    good_card = card_of(card, title: STEP["title"])
    { "an exit edited" => [good_card, comments_of(rest.first.sub("approve", "rework"), rest.last)],
      "an exit deleted" => [good_card, good.drop(1)],
      "an exit twice" => [good_card, good + [comment_of("c9", rest.last)]],
      "its title changed" => [good_card.merge("title" => "Other"), good] }.each do |what, (shown, comments)|
      status, result, = run_adapter(forward_step, reading(shown, comments))
      assert_equal [0, { **NOT_AS_SENT, **TRUST_REF }], [status, result], what
    end
  end

  # Its posts, where the poll asks for them: its exits' comments among them.
  def test_a_poll_says_what_a_steps_posts_say_now
    card, *rest = whole(forward_step)
    poll = lambda do |comments, asked: { "posts" => true }|
      items = [{ "key" => STEP_KEY, "ref" => "42", "kind" => "step", **asked }]
      routes = [{ "args" => %w[reaction list], "stdout" => [] }, *reading(card_of(card, title: STEP["title"]), comments)]
      run_adapter(v2("poll", items: items), routes).values_at(1, 3)
    end
    said, calls = poll.(comments_of(*rest))
    sent = said["posts"][STEP_KEY]
    assert_equal ["item", "option 1", "option 2"], sent.keys
    assert_equal [1, 2], said["signals"].map { |s| s["option"] }
    assert_operator calls.index(calls_of(calls, "card", "show").first), :>, calls.rindex { |c| c.first(2) == %w[reaction list] }

    _, forwarded, = run_step(forward_step)
    assert_equal sent, forwarded["posts"]
    reworded, = poll.(comments_of(rest.first.sub("approve", "rework"), rest.last, "<p>somebody's</p>"))
    assert_equal ["option 1"], sent.keys.reject { |name| sent[name] == reworded["posts"][STEP_KEY][name] }
    swapped, = poll.(comments_of(rest.first.sub("option 1", "option 2"), rest.last))
    assert_equal %w[item], swapped["posts"][STEP_KEY].select { |name, says| sent[name] == says }.keys

    unasked, calls = poll.(comments_of(*rest), asked: {})
    assert_equal [nil, []], [unasked["posts"], calls_of(calls, "card", "show")]
  end

  # A trust request (trust-and-step-hooks 17).

  TRUST_KEY = "trust-9c1e@acme/storefront"
  TRUST_TITLE = "Trust and run fix? (acme/storefront)"
  REACT = "React here\n\n👍 trust this workflow and start every run waiting on it\n👎 decline"
  REACT_HTML = "<p>React here<br><br>👍 trust this workflow and start every run waiting on it<br>👎 decline</p><p><code>wf:react</code></p>"
  ADDED_HTML = "<p>Also waiting:</p><pre>workflow   fix<br></pre><p><code>wf:added w-2</code></p>"
  TRUST_REF = { "ref" => "42", "url" => CARD_URL }.freeze
  NOT_AS_SENT = { "error" => "card 42 doesn't read as it was sent" }.freeze
  SAYS_ELSE = { "error" => "card 42 is already there for this, but says something else" }.freeze

  def trust_request(body: [{ "text" => "Trust \"this\" workflow?" }, { "literal" => "puts 'it''s'  \n" }], react: REACT, **more)
    item = { "kind" => "trust", "key" => TRUST_KEY, "project" => "acme/storefront", "title" => TRUST_TITLE, "body" => body, "choices" => [] }
    v2("forward", item: item.merge(react ? { "react" => react } : {}).merge(more.transform_keys(&:to_s)))
  end

  def add_request(body: [{ "text" => "Also waiting:" }, { "literal" => "workflow   fix" }], id: "w-2")
    v2("add", item: { "key" => TRUST_KEY, "ref" => "42" }, add: { "id" => id, "body" => body })
  end

  # HTML as Fizzy gives it back, and as its plain text.
  def rich(html) = "<div class=\"action-text-content\">\n  #{html.gsub("&quot;", '"').gsub("&#39;", "'").gsub(" ", "&nbsp;")}\n</div>\n"
  def plain(html) = CGI.unescapeHTML(html.gsub("&nbsp;", " ").gsub("</p>", "\n\n").gsub("<br>", "\n").gsub(/<[^>]*>/, "")).strip

  # A card, or one of its comments, that says this HTML.
  def card_of(html, **more)
    CARD.merge("title" => TRUST_TITLE, "creator" => user("owner@example.com"), "description" => plain(html), "description_html" => rich(html),
               **more.transform_keys(&:to_s))
  end

  def comment_of(id, html, by: "owner@example.com") = comment(id, "", by: by).merge("body" => { "plain_text" => plain(html), "html" => rich(html) })
  def comments_of(*htmls) = htmls.map.with_index(1) { |html, n| comment_of("c#{n}", html) }
  def system_comment(id, html) = comment_of(id, html, by: "").tap { |c| c["creator"]["role"] = "system" }
  def retitled(id = "s1") = system_comment(id, "Someone <strong>changed the title</strong> from “a” to “b”.")

  # The HTML a request is posted as, the card's first.
  def whole(request)
    _, _, _, calls = run_adapter(request)
    calls_of(calls, "card", "create").map { |c| flag(c, "--description_file") } + calls_of(calls, "comment", "create").map { |c| flag(c, "--body_file") }
  end

  # A card read back, once its comments are: those before the adapter posts any, if it reads them, then these.
  def reading(card, comments, before: nil)
    [*before && [{ "args" => %w[comment list], "times" => 1, "stdout" => before }, { "args" => %w[card list], "stdout" => [card] }],
     { "args" => %w[comment list], "stdout" => comments }, { "args" => %w[card show], "stdout" => card }, *default_routes]
  end

  def test_a_trust_request_is_posted_whole_with_the_react_comment_last
    request = trust_request(body: [{ "text" => "Trust?" }, { "literal" => LONG }])
    card, *rest = whole(request)
    status, result, err, calls = run_adapter(request, reading(card_of(card), comments_of(*rest)))
    assert_equal [0, "", "42", CARD_URL], [status, err, result["ref"], result["url"]]
    assert_equal TRUST_TITLE, flag(sole(calls_of(calls, "card", "create")), "--title")
    assert_equal ["wf:part 2", "wf:part 3", "wf:react"], markers_posted(calls)
    assert_equal REACT_HTML, flag(calls_of(calls, "comment", "create").last, "--body_file")
    assert_equal [["item", "part 2", "part 3", "react"], 3], [result["posts"].keys, result["parts"]]
    assert_equal 4, result["posts"].values.grep(/\A\h{64}\z/).uniq.size
    assert_equal LONG, [card, *rest].flat_map { |html| literals(html) }.join
    assert_operator calls.index(sole(calls_of(calls, "card", "show"))), :>, calls.rindex { |c| c.first(2) == %w[comment create] }
  end

  def test_one_too_long_posts_nothing_and_its_short_form_has_no_posts_to_check
    [{ body: [{ "literal" => LONG * 5 }] }, { react: "React here#{"!" * 131_072}" }].each do |long|
      status, result, _, calls = run_adapter(trust_request(**long))
      assert_equal [0, { "too_long" => true }, []], [status, result, calls]
    end
    status, result, _, calls = run_adapter(trust_request(react: nil))
    assert_equal [0, TRUST_REF, []], [status, result, calls_of(calls, "comment", "create")]
  end

  def test_a_repair_posts_no_react_comment_while_a_part_is_missing
    request = trust_request(body: [{ "literal" => LONG }])
    card, *rest = whole(request)
    have = comments_of(rest.first)
    routes = reading(card_of(card), comments_of(*rest), before: have)
    _, result, _, calls = run_adapter(request, routes)
    assert_equal ["wf:part 3", "wf:react"], markers_posted(calls)
    assert_equal ["item", "part 2", "part 3", "react"], result["posts"]&.keys

    failing = { "args" => %w[comment create], "exit" => 1, "stderr" => "Error: 502" }
    status, result, _, calls = run_adapter(request, [failing, *routes])
    assert_equal [1, { "error" => "fizzy: exit 1: Error: 502", **TRUST_REF }, ["wf:part 3"]], [status, result, markers_posted(calls)]

    # What was on the react comment may have been said without the part.
    status, result, _, calls = run_adapter(request, reading(card_of(card), [], before: comments_of(*rest.drop(1))))
    assert_equal [0, { **SAYS_ELSE, **TRUST_REF }, []], [status, result, markers_posted(calls)]
  end

  def test_a_trust_request_that_is_all_there_is_found_again
    card, *rest = whole(trust_request)
    _, result, _, calls = run_adapter(trust_request, reading(card_of(card), comments_of(*rest), before: comments_of(*rest)))
    assert_equal ["42", %w[item react], []], [result["ref"], result["posts"]&.keys, markers_posted(calls)]
  end

  # What people would approve must be what was sent, so one changed before it
  # was all out never is out.
  def test_a_request_that_does_not_read_as_it_was_sent_is_not_out
    card, react = whole(trust_request)
    good = comments_of(react)
    good_card = card_of(card)
    { "deleted" => [good_card, []],
      "somebody else's" => [good_card, [comment_of("c1", react, by: "mallory@example.com")]],
      "there twice" => [good_card, good + [comment_of("c2", react)]],
      "says something else" => [good_card, comments_of(react.sub("trust", "burn"))],
      "its card says something else" => [card_of(card.sub("puts", "gets")), good],
      "other spaces in its code" => [card_of(card.sub("puts ", "puts  ")), good],
      "its code hidden" => [card_of(card.sub("<pre>", '<pre style="display:none;">')), good],
      "its code made markup" => [card_of(card.sub("puts", "<s>puts</s>")), good],
      "its title changed" => [good_card.merge("title" => "Run fix?"), good],
      "its title changed and put back" => [good_card, good + [retitled]],
      "a picture on it" => [good_card.merge("image_url" => "https://x/1.png"), good],
      "a to-do on it" => [good_card.merge("steps" => [{ "content" => "wf: reviewed" }]), good],
      "its card somebody else's" => [good_card.merge("creator" => user("mallory@example.com")), good] }.each do |what, (shown, comments)|
      status, result, = run_adapter(trust_request, reading(shown, comments))
      assert_equal [0, { **NOT_AS_SENT, **TRUST_REF }], [status, result], what
    end

    status, result, = run_adapter(trust_request, [{ "args" => %w[card show], "exit" => 1, "stderr" => "Error: 502" }, *reading(good_card, good)])
    assert_equal [1, { "error" => "fizzy: exit 1: Error: 502", **TRUST_REF }], [status, result], "can't be read"
  end

  def test_an_added_run_is_one_comment
    status, result, err, calls = run_adapter(add_request, reading(card_of("x"), comments_of(ADDED_HTML), before: comments_of("<p>somebody's</p>")))
    assert_equal [0, "", %w[posts parts], ["added w-2"], 1], [status, err, result.keys, result["posts"]&.keys, result["parts"]]
    posted = sole(calls_of(calls, "comment", "create"))
    assert_equal ["42", ADDED_HTML], [flag(posted, "--card"), flag(posted, "--body_file")]

    there = comments_of(ADDED_HTML, REACT_HTML)
    _, again, _, calls = run_adapter(add_request, reading(card_of("x"), there))
    assert_equal [["added w-2"], []], [again["posts"]&.keys, markers_posted(calls)], "posted once, and only its own said"
    _, _, _, calls = run_adapter(add_request(id: "w-20"), reading(card_of("x"), there))
    assert_equal ["wf:added w-20"], markers_posted(calls), "another is another"
  end

  def test_a_long_added_run_goes_on_in_comments_of_its_own
    request = add_request(body: [{ "literal" => LONG }])
    posts = whole(request)
    names = ["added w-2", "added w-2 part 2", "added w-2 part 3"]
    assert_equal names.map { |n| "wf:#{n}" }, posts.map { |html| html[%r{<p><code>(wf:[^<]*)</code></p>\z}, 1] }
    _, result, _, calls = run_adapter(request, reading(card_of("x"), comments_of(*posts), before: comments_of(posts.first)))
    assert_equal [names, 3, names.drop(1).map { |n| "wf:#{n}" }], [result["posts"]&.keys, result["parts"], markers_posted(calls)]
    assert_equal [0, { "too_long" => true }, []], run_adapter(add_request(body: [{ "literal" => LONG * 5 }])).values_at(0, 1, 3)
  end

  def test_an_added_run_that_does_not_read_as_it_was_sent_is_an_error
    _, result, _, calls = run_adapter(add_request, reading(card_of("x"), comments_of(ADDED_HTML.sub("fix", "fxi"))))
    assert_equal [SAYS_ELSE, []], [result, markers_posted(calls)]
    [[], comments_of(ADDED_HTML, ADDED_HTML), comments_of(ADDED_HTML.sub("<pre>", '<pre style="color:white;">'))].each do |comments|
      _, result, = run_adapter(add_request, reading(card_of("x"), comments, before: comments_of(ADDED_HTML)))
      assert_equal NOT_AS_SENT, result
    end
  end

  def test_adding_to_a_deleted_card_says_it_is_gone
    status, result, _, calls = run_adapter(add_request, gone_routes)
    assert_equal [0, { "gone" => true }, []], [status, result, markers_posted(calls)]
    failing = { "args" => %w[comment list], "exit" => 1, "stderr" => "Error: 502" }
    assert_equal [1, { "error" => "fizzy: exit 1: Error: 502" }], run_adapter(add_request, [failing, *reading(card_of("x"), [])]).first(2)
  end

  TRUST_CARD = "<p>Trust?</p><p><code>wf:key #{TRUST_KEY}</code></p>"
  TRUST_POSTS = { part: "<p>Part 2 of 2</p><p><code>wf:part 2</code></p>", react: REACT_HTML, added: ADDED_HTML }.freeze

  # A trust request as polled, its card and comments as they are but for the changes.
  def poll_trust(card: card_of(TRUST_CARD), extra: [], routes: [], asked: true, **posts)
    comments = TRUST_POSTS.merge(posts).map { |name, post| post.is_a?(String) ? comment_of(name.to_s, post) : post }.compact + extra
    item = { "key" => TRUST_KEY, "ref" => "42", "kind" => "trust", **(asked ? { "react" => true } : {}) }
    run_adapter(v2("poll", items: [item]), routes + [{ "args" => %w[reaction list], "stdout" => [] }] + reading(card, comments))
  end

  def trust_posts(...) = poll_trust(...)[1]["posts"]&.fetch(TRUST_KEY)

  def test_reactions_on_the_react_comment_are_reported
    thumbs = ->(id, *list) { { "args" => ["reaction", "list", "--card", "42", "--comment", id], "stdout" => list } }
    routes = [thumbs.("react", reaction("👍"), reaction("👎🏽", by: "dev@example.com"), reaction("🎉")), thumbs.("n1", reaction("👎"))]
    before = Time.now.utc
    status, result, err, calls = poll_trust(extra: [comment("n1", "why?", by: "dev@example.com")], routes: routes)
    assert_equal [0, ""], [status, err]
    ats = result["signals"].filter_map { |s| s.delete("at") if s["kind"] != "comment" }
    assert_includes (before.to_i..Time.now.to_i), Time.iso8601(ats.uniq.first).to_i
    assert_equal [2, 1], [ats.size, ats.uniq.size]
    assert_equal [
      { "key" => TRUST_KEY, "kind" => "comment", "id" => "react", "author" => "owner@example.com", "text" => plain(REACT_HTML),
        "at" => "2026-12-10T10:41:09.123Z", "url" => "#{CARD_URL}/comments/react", "option" => nil, "react" => true },
      { "key" => TRUST_KEY, "kind" => "thumbs_up", "comment_id" => "react", "by" => "owner@example.com", "at_is_poll_time" => true },
      { "key" => TRUST_KEY, "kind" => "thumbs_down", "comment_id" => "react", "by" => "dev@example.com", "at_is_poll_time" => true },
      { "key" => TRUST_KEY, "kind" => "comment", "id" => "n1", "author" => "dev@example.com", "text" => "why?",
        "at" => "2026-12-10T10:41:09.123Z", "url" => "#{CARD_URL}/comments/n1", "option" => nil }
    ], result["signals"]
    assert_equal ["item", "part 2", "react", "added w-2"], result["posts"][TRUST_KEY].keys
    assert_operator calls.index(calls_of(calls, "card", "show").first), :>, calls.rindex { |c| c.first(2) == %w[reaction list] },
                    "read after the 👍s, so no change before one is missed"
    assert_equal 2, calls.drop(calls.rindex { |c| c.first(2) == %w[reaction list] } + 1).size
  end

  def test_both_thumbs_in_every_form_are_reported
    up = ["👍", "👍🏿", "👍\u{FE0F}", "👍🏽\u{FE0F}", "+1", ":+1:", " 👍 "]
    down = ["👎", "👎🏻", "👎🏼", "👎🏽", "👎🏾", "👎🏿", "👎\u{FE0F}", "👎🏽\u{FE0F}", "-1", ":-1:", " 👎\n"]
    no = ["👎👎", "👍👎", "no 👎", "-1!", "-2", "1", "−1", ":thumbsdown:", ""]
    list = (up + down + no).map { |content| reaction(content, by: "#{content}@example.com") }
    _, result, = poll_trust(routes: [{ "args" => %w[reaction list --card 42 --comment react], "stdout" => list }])
    kinds = result["signals"].drop(1).group_by { |s| s["kind"] }.transform_values { |signals| signals.map { |s| s["by"].delete_suffix("@example.com") } }
    assert_equal({ "thumbs_up" => up, "thumbs_down" => down }, kinds)
  end

  def test_somebody_elses_react_marker_is_nothing
    routes = %w[f1 react copy].map { |id| { "args" => ["reaction", "list", "--card", "42", "--comment", id], "stdout" => [reaction("👎")] } }
    forged = comment_of("f1", REACT_HTML, by: "mallory@example.com")
    quoted = comment_of("q1", "#{REACT_HTML}<p>says who?</p>")
    added = comment_of("f2", ADDED_HTML, by: "mallory@example.com")
    system = system_comment("s1", "Someone <strong>renamed</strong> this<br>wf:react")
    copy = comment_of("copy", REACT_HTML)
    status, result, = poll_trust(part: forged, extra: [quoted, added, system, copy], routes: routes)
    assert_equal 0, status
    assert_equal [["f1", nil], ["react", true], ["q1", nil], ["f2", nil], ["s1", nil], ["copy", nil]],
                 result["signals"].select { |s| s["kind"] == "comment" }.map { |s| s.values_at("id", "react") }
    assert_equal ["react"], result["signals"].filter_map { |s| s["comment_id"] }

    clean = trust_posts
    assert_equal clean, trust_posts(extra: [forged, quoted, added, system])
    refute_equal clean["react"], trust_posts(extra: [copy])["react"], "a second one of wf's own is a change"
  end

  def test_an_item_without_a_react_comment_has_none
    _, result, _, calls = poll_trust(asked: false)
    assert_equal [nil, nil], [result["signals"].first["react"], result["posts"]]
    assert_empty calls_of(calls, "card", "show")
  end

  def test_an_edited_card_or_comment_changes_its_fingerprint
    clean = trust_posts
    card = card_of(TRUST_CARD)
    { "item" => [{ card: card_of(TRUST_CARD.sub("?", "!")) }, { card: card_of(TRUST_CARD.sub("<p>", '<p style="display:none;">')) },
                 { card: card.merge("title" => "Other") }, { card: card.merge("id" => "03other") }, { extra: [retitled, retitled("s2")] },
                 { card: card.merge("image_url" => "https://x/1.png") }, { card: card.merge("steps" => [{ "content" => "reviewed" }]) }],
      "part 2" => [{ part: TRUST_POSTS[:part].sub("Part", "part") }, { part: comment_of("again", TRUST_POSTS[:part]) },
                   { part: TRUST_POSTS[:part].sub("Part", "<s>Part</s>") }],
      "react" => [{ react: REACT_HTML.sub("👎", "👎👎") }],
      "added w-2" => [{ added: ADDED_HTML.sub("fix", "fxi") }] }.each do |name, changes|
      changes.each do |change|
        now = trust_posts(**change)
        assert_equal clean.except(name), now.except(name), change
        refute_equal clean[name], now.fetch(name), change
      end
    end
  end

  # A card moves, closes and goes stale by itself on Fizzy, and people tidy
  # their boards: nothing it says changed.
  def test_a_card_moved_closed_or_reacted_to_is_not_edited
    moved = card_of(TRUST_CARD).merge("closed" => true, "postponed" => true, "golden" => true, "last_active_at" => "2026-12-12T10:00:00Z",
                                      "board" => { "id" => "b-other" }, "column" => { "id" => "c-asked" }, "tags" => ["wf"], "steps" => [], "image_url" => nil)
    said = [system_comment("s1", "<strong>Moved</strong> to “Done” by Someone"), comment("n1", "they changed the title from a to b")]
    react = comment_of("react", REACT_HTML).merge("updated_at" => "2026-12-12T10:00:00Z")
    assert_equal trust_posts, trust_posts(card: moved, extra: said, react: react)
  end

  # As one is that a restored backup has wf take for open.
  def test_a_closed_card_or_one_with_wfs_closing_comment_is_said_to_be_closed
    closing = "<p>Declined via fizzy.</p><p><code>wf:closed</code></p>"
    closed = card_of(TRUST_CARD).merge("closed" => true)
    [{ card: closed }, { extra: [comment_of("x1", closing)] }].each { |change| assert_equal [TRUST_KEY], poll_trust(**change)[1]["closed"], change }
    [{ card: card_of(TRUST_CARD).merge("closed" => false) }, { extra: [comment_of("x1", closing, by: "mallory@example.com")] },
     { card: closed, asked: false }].each { |change| assert_nil poll_trust(**change)[1]["closed"], change }
  end

  # Fizzy gives HTML back its own way; what's compared is one reading with another.
  def test_a_reformatted_post_has_a_steady_fingerprint
    card, react = whole(trust_request)
    refute_includes rich(card), card, "not as it was sent"
    _, sent, = run_adapter(trust_request, reading(card_of(card), [comment_of("react", react)]))
    assert_equal sent["posts"].values_at("item", "react"), trust_posts(card: card_of(card), react: react).values_at("item", "react")
  end

  def test_a_deleted_part_is_missing_from_posts
    clean = trust_posts
    { "part 2" => [{ part: nil }, { part: comment_of("part", TRUST_POSTS[:part], by: "mallory@example.com") }, { part: "<p>Part 2 of 2</p>" }],
      "react" => [{ react: nil }], "added w-2" => [{ added: nil }],
      "item" => [{ card: card_of("<p>Trust?</p>") }, { card: card_of(TRUST_CARD.sub("9c1e", "0000")) },
                 { card: card_of(TRUST_CARD, creator: user("mallory@example.com")) }] }.each do |name, changes|
      changes.each { |change| assert_equal clean.except(name), trust_posts(**change), [name, change] }
    end
  end

  def test_a_card_that_cannot_be_read_back_is_an_error_not_fewer_posts
    { { "exit" => 1, "stderr" => "Error: 502" } => "fizzy: exit 1: Error: 502", { "stdout" => "<html>" } => "fizzy: not JSON: <html>" }.each do |said, why|
      status, result, = poll_trust(routes: [{ "args" => %w[card show], **said }])
      assert_equal [0, { "signals" => [], "errors" => { TRUST_KEY => "42: #{why}" } }], [status, result]
    end
  end

  # As under systemd without LANG: text in and out is UTF-8 all the same.
  C_LOCALE = { "LC_ALL" => "C", "LANG" => nil }.freeze

  def test_every_verb_speaks_utf_8_without_a_utf_8_locale
    text = "Größe — 👍 or 日本?"
    question = QUESTION.merge("text" => text, "options" => [{ "label" => "Ja 👍", "description" => "größer" }])
    settings = { "board" => "Fragen 📥", "column" => "Für mich" }
    places = [{ "args" => %w[board list], "stdout" => [{ "id" => "b-1", "name" => "Fragen 📥" }] },
              { "args" => %w[column list], "stdout" => [{ "id" => "c-1", "name" => "Für mich" }] }]
    status, result, err, calls = run_adapter(forward(settings: settings, question: question), places + default_routes, locale: C_LOCALE)
    assert_equal [0, "", "42"], [status, err, result["ref"]]
    create = sole(calls_of(calls, "card", "create"))
    assert_equal ["b-1", text], [flag(create, "--board"), flag(create, "--title")]
    assert_includes flag(create, "--description_file"), text
    assert_equal "<p>1. Ja 👍 — größer</p><p><code>wf:option 1</code></p>", flag(sole(calls_of(calls, "comment", "create")), "--body_file")

    found = [{ "args" => %w[comment list], "stdout" => [comment("o1", "1. Ja 👍 — größer\nwf:option 1")] }] + places +
            default_routes(cards: [CARD.merge("creator" => user("owner@example.com"), "description" => "#{text}\n\nwf:key #{KEY}")])
    status, result, _, calls = run_adapter(forward(settings: settings, question: question), found, locale: C_LOCALE)
    assert_equal [0, "42", []], [status, result["ref"], calls_of(calls, "comment", "create")]

    routes = poll_routes({ "n1" => [reaction("👍🏽"), reaction("🎉")] }, comments: [comment("n1", "schön 👍")])
    status, result, = run_adapter(poll_request, routes, locale: C_LOCALE)
    assert_equal [0, ["schön 👍", nil]], [status, result["signals"].map { |s| s["text"] }]

    close = close_request.merge("outcome" => { "kind" => "answered_remote", "text" => "Answered: 👍 größer." })
    status, result, _, calls = run_adapter(close, locale: C_LOCALE)
    assert_equal [0, {}], [status, result]
    assert_includes flag(sole(calls_of(calls, "comment", "create")), "--body_file"), "Answered: 👍 größer."
  end

  def test_a_trust_request_reads_back_without_a_utf_8_locale
    request = trust_request(body: [{ "literal" => "Größe — 日本\n" }])
    card, *rest = whole(request)
    status, result, err, = run_adapter(request, reading(card_of(card), comments_of(*rest), before: []), locale: C_LOCALE)
    assert_equal [0, "", %w[item react]], [status, err, result["posts"]&.keys]
  end

  def test_fizzy_failing_in_utf_8_is_the_error_without_a_utf_8_locale
    status, result, err, = run_adapter(forward, [{ "args" => [], "stderr" => "✗ größer", "exit" => 1 }], locale: C_LOCALE)
    assert_equal [1, { "error" => "fizzy: exit 1: ✗ größer" }, "fizzy: exit 1: ✗ größer\n"], [status, result, err]
  end
end
