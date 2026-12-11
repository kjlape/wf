# frozen_string_literal: true

require "test_helper"
require "open3"
require "json"

# Inbox hooks 08: adapters/fizzy/wf-hook-fizzy, forward and close, run as a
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

  # Runs the adapter on req with the stub answering from routes; yields
  # [status, result (parsed), stderr, calls (each stub argv)].
  def run_adapter(req, routes = default_routes)
    with_tmp do |dir|
      bin = File.join(dir, "bin")
      Dir.mkdir(bin)
      File.symlink(STUB, File.join(bin, "fizzy"))
      File.write(File.join(dir, "routes.json"), JSON.generate(routes))
      env = { "PATH" => "#{bin}:#{ENV.fetch("PATH")}", "FIZZY_STUB_LOG" => File.join(dir, "log"),
              "FIZZY_STUB_ROUTES" => File.join(dir, "routes.json") }
      out, err, st = Open3.capture3(env, ADAPTER, stdin_data: JSON.generate(req))
      log = File.join(dir, "log")
      calls = File.exist?(log) ? File.readlines(log).map { |l| JSON.parse(l) } : []
      return [st.exitstatus, JSON.parse(out), err, calls]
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
    body = flag(create, "--description")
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
                 comments.map { |c| flag(c, "--body") }
    assert_operator calls.index(sole(calls_of(calls, "card", "create"))), :<, calls.index(comments.first)
  end

  def test_a_question_without_options_asks_for_a_comment_and_posts_none
    _, result, _, calls = run_adapter(forward(question: QUESTION.merge("options" => [])))
    assert_equal "42", result["ref"]
    body = flag(sole(calls_of(calls, "card", "create")), "--description")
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

  def test_the_title_is_the_first_non_empty_line_and_an_empty_description_is_dropped
    question = QUESTION.merge("text" => "\n  \nTabs or spaces?\nmore",
                              "options" => [{ "label" => "Spaces", "description" => "" }])
    _, _, _, calls = run_adapter(forward(question: question))
    assert_equal "Tabs or spaces?", flag(sole(calls_of(calls, "card", "create")), "--title")
    assert_equal "<p>1. Spaces</p><p><code>wf:option 1</code></p>", flag(sole(calls_of(calls, "comment", "create")), "--body")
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
    cards = [{ "number" => 7, "description" => "wf:key #{KEY}0", "url" => "https://x/7" },
             { "number" => 41, "description" => "Question\nwf:key #{KEY}", "url" => "https://app.fizzy.example/123/cards/41" }]
    options = [1, 2].map { |n| { "id" => "o#{n}", "body" => { "plain_text" => "#{n}. x\nwf:option #{n}" } } }
    routes = [{ "args" => %w[comment list], "stdout" => options }] + default_routes(cards: cards)
    status, result, _, calls = run_adapter(forward, routes)
    assert_equal [0, { "ref" => "41", "url" => "https://app.fizzy.example/123/cards/41" }], [status, result]
    list = sole(calls_of(calls, "card", "list"))
    assert_equal ["b-inbox", "all"], [flag(list, "--board"), flag(list, "--indexed-by")]
    assert_includes list, "--all"
    assert_empty calls_of(calls, "card", "create") + calls_of(calls, "comment", "create") + calls_of(calls, "card", "column")
  end

  def test_forward_of_an_existing_card_posts_only_its_missing_option_comments
    cards = [{ "number" => 41, "description" => "wf:key #{KEY}", "url" => "https://app.fizzy.example/123/cards/41" }]
    comments = [{ "id" => "o2", "body" => { "plain_text" => "2. Tabs\nwf:option 2" } },
                { "id" => "o9", "body" => { "plain_text" => "see wf:option 12 and wf:option 1x" } }]
    routes = [{ "args" => %w[comment list], "stdout" => comments }] + default_routes(cards: cards)
    status, result, _, calls = run_adapter(forward, routes)
    assert_equal [0, "41"], [status, result["ref"]]
    assert_includes sole(calls_of(calls, "comment", "list")), "--all"
    assert_equal "41", flag(sole(calls_of(calls, "comment", "list")), "--card")
    posted = sole(calls_of(calls, "comment", "create"))
    assert_equal ["41", "<p>1. Spaces — matches the rest of the repo</p><p><code>wf:option 1</code></p>"],
                 [flag(posted, "--card"), flag(posted, "--body")]
    assert_empty calls_of(calls, "card", "create")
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

  def test_close_comments_with_the_closed_marker_then_closes_the_card
    status, result, _, calls = run_adapter(close_request)
    assert_equal [0, {}], [status, result]
    comment = sole(calls_of(calls, "comment", "create"))
    assert_equal "42", flag(comment, "--card")
    assert_equal "<p>Answered via fizzy (owner@example.com): picked Spaces.</p><p><code>wf:closed</code></p>",
                 flag(comment, "--body")
    close = sole(calls_of(calls, "card", "close"))
    assert_equal "42", close[2]
    assert_operator calls.index(comment), :<, calls.index(close)
  end

  def test_a_retried_close_does_not_post_a_second_closed_comment
    routes = default_routes.map do |r|
      next r unless r["args"] == %w[comment list]

      r.merge("stdout" => [{ "id" => "c9", "body" => { "plain_text" => "Answered.\nwf:closed" } }])
    end
    _, result, _, calls = run_adapter(close_request, routes)
    assert_equal({}, result)
    assert_empty calls_of(calls, "comment", "create")
    assert_equal 1, calls_of(calls, "card", "close").size
  end
end
