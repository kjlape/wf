# frozen_string_literal: true

require "test_helper"
require "open3"
require "json"

# Inbox hooks 06: the GitHub Issues adapter, adapters/github-issues/wf-hook-github,
# run as a process the way wf runs it, with test/fixtures/gh-stub as `gh`
# first on PATH. Nothing here reaches GitHub: the stub records every call and
# answers from the routes a test gives it.
class AdapterGithubTest < Minitest::Test
  include WfTestHelpers

  ADAPTER = File.expand_path("../adapters/github-issues/wf-hook-github", __dir__)
  STUB = File.expand_path("fixtures/gh-stub", __dir__)

  KEY = "r-3f2a:9@acme/storefront"
  SETTINGS = { "repos" => { "acme/storefront" => "example/inbox" } }.freeze
  OPTIONS = [{ "label" => "Spaces", "description" => "matches the rest of the repo" },
             { "label" => "Tabs", "description" => nil }].freeze
  URL = "https://github.com/example/inbox/issues/12"

  def forward_request(settings: SETTINGS, project: "acme/storefront", text: "Tabs or spaces for the config file?",
                      options: OPTIONS)
    { "protocol" => 1, "verb" => "forward", "hook" => { "name" => "github", "settings" => settings },
      "question" => { "key" => "r-3f2a:9@#{project}", "project" => project, "run" => "r-3f2a", "seq" => 9,
                      "workflow" => "fix", "step" => "build", "role" => "dev", "text" => text,
                      "options" => options, "asked_at" => "2026-12-10T10:41:07Z" } }
  end

  def close_request(ref: "example/inbox#12")
    { "protocol" => 1, "verb" => "close", "hook" => { "name" => "github", "settings" => SETTINGS },
      "item" => { "key" => KEY, "ref" => ref },
      "outcome" => { "kind" => "answered_remote", "text" => "Answered via github (octocat): picked Spaces." } }
  end

  # The routes of a repository with the wf label but no issue for the key yet.
  def fresh_routes(labels: ["wf"])
    [{ "argv" => %w[issue list], "stdout" => "[]\n" },
     { "argv" => %w[label list], "stdout" => "#{JSON.generate(labels.map { |l| { "name" => l } })}\n" },
     { "argv" => %w[label create], "stdout" => "" },
     { "argv" => %w[issue create], "stdout" => "#{URL}\n" },
     { "argv" => %w[issue comment], "stdout" => "#{URL}#issuecomment-1\n" },
     { "argv" => %w[issue close], "stdout" => "" },
     reading]
  end

  # The account the adapter runs as, unless a test's own routes say otherwise.
  LOGIN = { "argv" => %w[api user], "stdout" => JSON.generate("login" => "octocat", "id" => 583_231) }.freeze

  # Runs the adapter once with the stub: [status, result (parsed), stderr, gh calls].
  def run_adapter(request, routes, locale: {})
    with_tmp do |dir|
      bin = File.join(dir, "bin")
      Dir.mkdir(bin)
      File.symlink(STUB, File.join(bin, "gh"))
      File.write(File.join(dir, "routes.json"), JSON.generate(routes + [LOGIN]))
      env = { "PATH" => "#{bin}:#{ENV.fetch("PATH")}", "GH_STUB_LOG" => File.join(dir, "gh.log"),
              "GH_STUB_ROUTES" => File.join(dir, "routes.json") }.merge(locale)
      out, err, st = Open3.capture3(env, ADAPTER, stdin_data: JSON.generate(request))
      calls = File.exist?(env["GH_STUB_LOG"]) ? File.readlines(env["GH_STUB_LOG"], encoding: "UTF-8").map { |l| JSON.parse(l) } : []
      [st.exitstatus, JSON.parse(out.force_encoding("UTF-8")), err.force_encoding("UTF-8"), calls]
    end
  end

  def flag(argv, name) = argv[argv.index(name) + 1]
  def flags(argv, name) = argv.each_index.select { |i| argv[i] == name }.map { |i| argv[i + 1] }
  def calls_of(calls, *verb) = calls.select { |c| c.first(verb.size) == verb }

  def created(calls)
    creates = calls_of(calls, "issue", "create")
    assert_equal 1, creates.size, "one gh issue create, got #{creates.size}"
    creates.first
  end

  def test_forward_opens_one_labelled_issue_with_the_question_and_a_comment_per_option
    status, result, err, calls = run_adapter(forward_request, fresh_routes)
    assert_equal [0, ""], [status, err]
    assert_equal({ "ref" => "example/inbox#12", "url" => URL }, result)

    create = created(calls)
    assert_equal "example/inbox", flag(create, "--repo")
    assert_equal "Tabs or spaces for the config file?", flag(create, "--title")
    assert_equal ["wf", "wf:acme/storefront"], flags(create, "--label")
    body = flag(create, "--body-file")
    assert_includes body, "Tabs or spaces for the config file?"
    assert_includes body, "run r-3f2a · acme/storefront · build · dev"
    assert_includes body, "👍 the option you pick. To add a note, comment first, then 👍 the option. " \
                          "To answer in your own words, comment and 👍 your own comment."
    assert_includes body, "<!-- wf:key #{KEY} -->"

    comments = calls_of(calls, "issue", "comment")
    assert_equal [%w[12 example/inbox]] * 2, comments.map { |c| [c[2], flag(c, "--repo")] }
    assert_equal ["1. Spaces — matches the rest of the repo\n\n<!-- wf:option 1 -->",
                  "2. Tabs\n\n<!-- wf:option 2 -->"], comments.map { |c| flag(c, "--body-file") }
    assert_equal [%w[issue list], %w[label list], %w[label create], %w[issue create], %w[issue comment],
                  %w[issue comment]], calls.map { |c| c.first(2) }
  end

  def test_forward_looks_for_the_keys_marker_first_across_open_and_closed_issues
    _, _, _, calls = run_adapter(forward_request, fresh_routes)
    list = calls.first
    assert_equal %w[issue list], list.first(2)
    assert_equal "example/inbox", flag(list, "--repo")
    assert_equal "wf", flag(list, "--label")
    assert_equal "all", flag(list, "--state")
    assert_includes flag(list, "--search"), %("wf:key #{KEY}")
    assert_equal "number,url,body,author", flag(list, "--json")
  end

  def test_an_issue_already_carrying_the_keys_marker_is_returned_and_nothing_is_created
    found = [{ "number" => 7, "url" => "https://github.com/example/inbox/issues/7",
               "author" => { "login" => "octocat" }, "body" => "Other?\n\n<!-- wf:key r-3f2a:99@acme/storefront -->" },
             { "number" => 12, "url" => URL, "author" => { "login" => "octocat" }, "body" => "Tabs?\n\n<!-- wf:key #{KEY} -->" }]
    options = [{ "id" => 2001, "user" => OCTOCAT, "body" => "1. Spaces — matches the rest of the repo\n\n<!-- wf:option 1 -->" },
               { "id" => 2002, "user" => OCTOCAT, "body" => "2. Tabs\n\n<!-- wf:option 2 -->" }]
    routes = [{ "argv" => %w[issue list], "stdout" => JSON.generate(found) },
              { "argv" => ["api", "repos/example/inbox/issues/12/comments"], "stdout" => JSON.generate([options]) }]
    status, result, err, calls = run_adapter(forward_request, routes)
    assert_equal [0, ""], [status, err]
    assert_equal({ "ref" => "example/inbox#12", "url" => URL }, result)
    assert_equal [%w[issue list], %w[api user], %w[api repos/example/inbox/issues/12/comments]],
                 calls.map { |c| c.first(2) }, "the login is looked up once"
  end

  # A forward cut short after the issue was created (an option comment failed)
  # is completed by the next forward: the missing option comments are posted,
  # the ones there are not posted again.
  def test_a_found_issue_missing_option_comments_gets_only_the_missing_ones
    found = [{ "number" => 12, "url" => URL, "author" => { "login" => "octocat" }, "body" => "Tabs?\n\n<!-- wf:key #{KEY} -->" }]
    comments = [{ "id" => 2001, "user" => OCTOCAT, "body" => "1. Spaces — matches the rest of the repo\n\n<!-- wf:option 1 -->" },
                { "id" => 2003, "user" => OCTOCAT, "body" => "the owner, quoting wf:option 2 without the marker" }]
    routes = [{ "argv" => %w[issue list], "stdout" => JSON.generate(found) },
              { "argv" => ["api", "repos/example/inbox/issues/12/comments"],
                "stdout" => JSON.generate([[comments.first], [comments.last]]) },
              { "argv" => %w[issue comment], "stdout" => "#{URL}#issuecomment-2004\n" }]
    status, result, err, calls = run_adapter(forward_request, routes)
    assert_equal [0, "", { "ref" => "example/inbox#12", "url" => URL }], [status, err, result]
    assert_empty calls_of(calls, "issue", "create")
    posted = calls_of(calls, "issue", "comment")
    assert_equal [%w[12 example/inbox]], posted.map { |c| [c[2], flag(c, "--repo")] }
    assert_equal ["2. Tabs\n\n<!-- wf:option 2 -->"], posted.map { |c| flag(c, "--body-file") }
  end

  def test_a_found_issue_for_a_question_without_options_reads_no_comments
    found = [{ "number" => 12, "url" => URL, "author" => { "login" => "octocat" }, "body" => "Tabs?\n\n<!-- wf:key #{KEY} -->" }]
    routes = [{ "argv" => %w[issue list], "stdout" => JSON.generate(found) }]
    status, result, _, calls = run_adapter(forward_request(options: []), routes)
    assert_equal [0, { "ref" => "example/inbox#12", "url" => URL }], [status, result]
    assert_equal [%w[issue list], %w[api user]], calls.map { |c| c.first(2) }
  end

  def test_missing_labels_are_created_and_existing_ones_left_alone
    _, _, _, calls = run_adapter(forward_request, fresh_routes(labels: []))
    creates = calls_of(calls, "label", "create")
    assert_equal ["wf", "wf:acme/storefront"], creates.map { |c| c[2] }
    creates.each do |c|
      assert_equal "example/inbox", flag(c, "--repo")
      assert_includes c, "--force"
    end

    _, _, _, calls = run_adapter(forward_request, fresh_routes(labels: ["wf", "wf:acme/storefront"]))
    assert_empty calls_of(calls, "label", "create")
  end

  # gh prints nothing at all, not [], when no label matches --search.
  def test_a_repository_with_no_wf_label_yet_gets_both
    routes = [{ "argv" => %w[label list], "stdout" => "" }] + fresh_routes
    status, result, err, calls = run_adapter(forward_request, routes)
    assert_equal [0, URL, ""], [status, result["url"], err]
    assert_equal ["wf", "wf:acme/storefront"], calls_of(calls, "label", "create").map { |c| c[2] }
  end

  def test_a_question_without_options_posts_no_option_comments
    status, result, _, calls = run_adapter(forward_request(options: []), fresh_routes)
    assert_equal [0, { "ref" => "example/inbox#12", "url" => URL }], [status, result]
    assert_empty calls_of(calls, "issue", "comment")
    body = flag(created(calls), "--body-file")
    assert_includes body, "Comment to answer."
    refute_includes body, "👍"
  end

  def test_the_title_is_the_questions_first_line_cut_at_80
    text = "#{"Which of these should the config file use, given what the rest of the repo does? " * 2}\nMore detail."
    _, _, _, calls = run_adapter(forward_request(text: text), fresh_routes)
    create = created(calls)
    title = flag(create, "--title")
    assert_equal 80, title.length
    assert title.start_with?("Which of these should the config file use")
    assert title.end_with?("…")
    assert_includes flag(create, "--body-file"), text.strip
  end

  # GitHub refuses a body over 65,536 characters; one command-line argument
  # holds at most 128 KiB.
  def test_an_over_long_question_option_or_outcome_is_cut_and_keeps_its_marker
    ["x" * 262_144, "👍" * 65_536].each do |long|
      options = [{ "label" => "Spaces", "description" => long }, { "label" => long, "description" => nil }]
      status, result, _, calls = run_adapter(forward_request(text: long, options: options), fresh_routes)
      assert_equal [0, "example/inbox#12"], [status, result["ref"]]
      close = close_request.merge("outcome" => { "kind" => "answered_remote", "text" => long })
      status, result, _, closed = run_adapter(close, fresh_routes)
      assert_equal [0, {}], [status, result]

      bodies = [created(calls), *calls_of(calls, "issue", "comment"), closed.first].map { |c| flag(c, "--body-file") }
      bodies.each { |b| assert_operator b.length, :<=, 65_536 }
      bodies.each { |b| assert_operator b.length, :>, 30_000 }
      assert_equal ["<!-- wf:key #{KEY} -->", "<!-- wf:option 1 -->", "<!-- wf:option 2 -->", "<!-- wf:closed -->"],
                   bodies.map { |b| b.lines.last }
      assert_includes bodies[0], "#{long[0]}…\n\nrun r-3f2a · acme/storefront · build · dev\n\n👍 the option"
      bodies.drop(1).each { |b| assert_match(/#{long[0]}…\n\n<!-- /, b) }
    end
  end

  def test_a_question_that_just_fits_is_not_cut
    room = 65_536 - "\n\nrun r-3f2a · acme/storefront · build · dev\n\nComment to answer.\n\n<!-- wf:key #{KEY} -->".length
    [room, room + 1].each do |size|
      _, _, _, calls = run_adapter(forward_request(text: "x" * size, options: []), fresh_routes)
      body = flag(created(calls), "--body-file")
      assert_equal [65_536, size > room], [body.length, body.include?("…")]
    end
  end

  # GitHub refuses a label over 50 characters, and a description over 100.
  def test_a_long_projects_label_is_cut_and_stays_its_own
    labels = %w[one two].map do |tail|
      project = "acme/#{"storefront-" * 12}#{tail}"
      _, _, _, calls = run_adapter(forward_request(settings: { "default_repo" => "example/inbox" }, project: project), fresh_routes)
      label = calls_of(calls, "label", "create").first
      assert_equal ["wf", label[2]], flags(created(calls), "--label")
      assert_equal [50, true], [label[2].length, label[2].start_with?("wf:acme/storefront-")]
      assert_match(/…\h{6}\z/, label[2])
      assert_equal [100, "…"], [flag(label, "--description").length, flag(label, "--description")[-1]]
      label[2]
    end
    refute_equal(*labels)
    assert_equal 50, "wf:#{"a" * 47}".length
    _, _, _, calls = run_adapter(forward_request(settings: { "default_repo" => "example/inbox" }, project: "a" * 47), fresh_routes)
    assert_equal "wf:#{"a" * 47}", flags(created(calls), "--label").last, "one that fits is left alone"
  end

  def test_an_unmapped_project_is_not_forwarded_and_says_why
    status, result, err, calls = run_adapter(forward_request(project: "example/app"), fresh_routes)
    assert_equal [0, { "error" => "no repo for example/app" }, ""], [status, result, err]
    assert_empty calls
  end

  def test_default_repo_covers_an_unmapped_project
    settings = SETTINGS.merge("default_repo" => "example/catchall")
    routes = fresh_routes.map do |r|
      r["argv"] == %w[issue create] ? r.merge("stdout" => "https://github.com/example/catchall/issues/3\n") : r
    end
    status, result, _, calls = run_adapter(forward_request(settings: settings, project: "example/app"), routes)
    assert_equal [0, { "ref" => "example/catchall#3", "url" => "https://github.com/example/catchall/issues/3" }],
                 [status, result]
    assert_equal ["example/catchall"], calls.map { |c| flag(c, "--repo") }.uniq
    assert_equal ["wf", "wf:example/app"], flags(created(calls), "--label")
  end

  def test_a_mapped_project_uses_its_repo_over_default_repo
    settings = SETTINGS.merge("default_repo" => "example/catchall")
    _, _, _, calls = run_adapter(forward_request(settings: settings), fresh_routes)
    assert_equal ["example/inbox"], calls.map { |c| flag(c, "--repo") }.uniq
  end

  def test_a_failing_gh_answers_error_with_what_gh_said
    routes = [{ "argv" => %w[issue list], "stderr" => "HTTP 401: Bad credentials\n", "exit" => 1 }]
    status, result, err, = run_adapter(forward_request, routes)
    assert_equal 1, status
    assert_equal({ "error" => "gh: exit 1: HTTP 401: Bad credentials" }, result)
    assert_includes err, "HTTP 401: Bad credentials"
  end

  def test_what_gh_prints_on_stdout_is_not_its_reason
    routes = [{ "argv" => %w[issue list], "stdout" => JSON.generate("error" => "on stdout"), "exit" => 1 }]
    assert_equal({ "error" => "gh: exit 1" }, run_adapter(forward_request, routes)[1])
  end

  def test_close_comments_with_the_outcome_and_its_marker_then_closes
    status, result, err, calls = run_adapter(close_request, fresh_routes)
    assert_equal [0, {}, ""], [status, result, err]
    assert_equal [%w[issue comment], %w[issue close]], calls.map { |c| c.first(2) }
    comment, close = calls
    assert_equal ["12", "example/inbox"], [comment[2], flag(comment, "--repo")]
    assert_equal "Answered via github (octocat): picked Spaces.\n\n<!-- wf:closed -->", flag(comment, "--body-file")
    assert_equal ["12", "example/inbox"], [close[2], flag(close, "--repo")]
  end

  def test_closing_an_issue_already_closed_is_fine
    routes = fresh_routes.map do |r|
      r["argv"] == %w[issue close] ? r.merge("stderr" => "! Issue example/inbox#12 (Tabs?) is already closed\n") : r
    end
    status, result, = run_adapter(close_request, routes)
    assert_equal [0, {}], [status, result]
  end

  # Inbox hooks 07: poll. Canned gh api JSON in the shape of GitHub's REST
  # responses (issue comments and their reactions), as `gh api --paginate
  # --slurp` prints it: one array per page.
  COMMENTS_PATH = "repos/example/inbox/issues/12/comments"
  OCTOCAT = { "login" => "octocat", "id" => 583_231, "type" => "User" }.freeze
  HUBOT = { "login" => "hubot", "id" => 480_938, "type" => "User" }.freeze

  def poll_request(items = [{ "key" => KEY, "ref" => "example/inbox#12" }])
    { "protocol" => 1, "verb" => "poll", "hook" => { "name" => "github", "settings" => SETTINGS }, "items" => items }
  end

  def gh_comment(id, body, at, user: OCTOCAT, issue: URL, plus_one: 0, total: plus_one)
    { "id" => id, "node_id" => "IC_#{id}", "html_url" => "#{issue}#issuecomment-#{id}",
      "issue_url" => issue.sub("https://github.com/", "https://api.github.com/repos/"), "user" => user,
      "body" => body, "created_at" => at, "updated_at" => at, "author_association" => "OWNER",
      "reactions" => { "url" => "https://api.github.com/repos/example/inbox/issues/comments/#{id}/reactions",
                       "total_count" => total, "+1" => plus_one, "-1" => 0, "laugh" => 0, "hooray" => 0,
                       "confused" => 0, "heart" => total - plus_one, "rocket" => 0, "eyes" => 0 } }
  end

  def gh_reaction(id, content, at, user: OCTOCAT)
    { "id" => id, "node_id" => "REA_#{id}", "user" => user, "content" => content, "created_at" => at }
  end

  # The issue of the slice's "done when": two option comments, octocat's own
  # note from the same account, a 👍 by octocat on option 2 (beside hubot's
  # heart), hubot's heart on option 1, and wf's closing comment.
  def thread_routes
    comments = [
      gh_comment(2001, "1. Spaces — matches the rest of the repo\n\n<!-- wf:option 1 -->", "2026-12-10T10:41:09Z",
                 total: 1),
      gh_comment(2002, "2. Tabs\n\n<!-- wf:option 2 -->", "2026-12-10T10:41:10Z", plus_one: 1, total: 2),
      gh_comment(2003, "and fix .editorconfig while you are there", "2026-12-10T11:02:30Z"),
      gh_comment(2004, "Answered via github (octocat): picked Tabs.\n\n<!-- wf:closed -->", "2026-12-10T11:04:00Z")
    ]
    [{ "argv" => ["api", COMMENTS_PATH], "stdout" => JSON.generate([comments.first(2), comments.drop(2)]) },
     { "argv" => ["api", "repos/example/inbox/issues/comments/2001/reactions"],
       "stdout" => JSON.generate([[gh_reaction(91, "heart", "2026-12-10T11:00:00Z", user: HUBOT)]]) },
     { "argv" => ["api", "repos/example/inbox/issues/comments/2002/reactions"],
       "stdout" => JSON.generate([[gh_reaction(92, "heart", "2026-12-10T11:01:00Z", user: HUBOT),
                                   gh_reaction(93, "+1", "2026-12-10T11:03:12Z")]]) }]
  end

  def test_poll_reports_every_comment_and_every_thumbs_up_with_author_time_and_url
    status, result, err, calls = run_adapter(poll_request, thread_routes)
    assert_equal [0, ""], [status, err]
    assert_equal [
      { "key" => KEY, "kind" => "comment", "id" => "2001", "author" => "octocat",
        "text" => "1. Spaces — matches the rest of the repo\n\n<!-- wf:option 1 -->", "at" => "2026-12-10T10:41:09Z",
        "url" => "#{URL}#issuecomment-2001", "option" => 1 },
      { "key" => KEY, "kind" => "comment", "id" => "2002", "author" => "octocat",
        "text" => "2. Tabs\n\n<!-- wf:option 2 -->", "at" => "2026-12-10T10:41:10Z",
        "url" => "#{URL}#issuecomment-2002", "option" => 2 },
      { "key" => KEY, "kind" => "comment", "id" => "2003", "author" => "octocat",
        "text" => "and fix .editorconfig while you are there", "at" => "2026-12-10T11:02:30Z",
        "url" => "#{URL}#issuecomment-2003", "option" => nil },
      { "key" => KEY, "kind" => "thumbs_up", "comment_id" => "2002", "by" => "octocat", "at" => "2026-12-10T11:03:12Z" }
    ], result["signals"].sort_by { |s| [s["kind"], s["id"].to_s] }
    assert_equal [%w[api user], ["api", COMMENTS_PATH]], calls.first(2).map { |c| c.first(2) }
    list = calls[1]
    assert_includes list, "--paginate"
    assert_includes list, "--slurp"
  end

  def test_poll_asks_for_reactions_only_on_comments_with_a_thumbs_up
    _, _, _, calls = run_adapter(poll_request, thread_routes)
    asked = calls_of(calls, "api").map { |c| c[1] }.grep(/reactions/)
    assert_equal %w[2002], asked.map { |p| p[%r{comments/(\d+)/reactions}, 1] }
    calls_of(calls, "api").drop(1).each { |c| assert_includes c, "--paginate" }
  end

  def test_poll_reports_a_thumbs_up_on_the_owners_own_comment
    comments = [gh_comment(2003, "Neither: use the repo's .editorconfig", "2026-12-10T11:02:30Z", plus_one: 1)]
    routes = [{ "argv" => ["api", COMMENTS_PATH], "stdout" => JSON.generate([comments]) },
              { "argv" => ["api", "repos/example/inbox/issues/comments/2003/reactions"],
                "stdout" => JSON.generate([[gh_reaction(93, "+1", "2026-12-10T11:02:40Z")],
                                           [gh_reaction(94, "+1", "2026-12-10T11:05:00Z", user: HUBOT)]]) }]
    _, result, = run_adapter(poll_request, routes)
    thumbs = result["signals"].select { |s| s["kind"] == "thumbs_up" }
    assert_equal [%w[2003 octocat 2026-12-10T11:02:40Z], %w[2003 hubot 2026-12-10T11:05:00Z]],
                 thumbs.map { |s| s.values_at("comment_id", "by", "at") }
    assert_nil result["signals"].find { |s| s["kind"] == "comment" }["option"]
  end

  def test_poll_covers_every_item_in_one_call
    other = "https://github.com/example/inbox/issues/13"
    routes = thread_routes + [
      { "argv" => ["api", "repos/example/inbox/issues/13/comments"],
        "stdout" => JSON.generate([[gh_comment(3001, "ship it", "2026-12-10T12:00:00Z", user: HUBOT, issue: other)]]) }
    ]
    items = [{ "key" => KEY, "ref" => "example/inbox#12" },
             { "key" => "r-77c0:4@example/app", "ref" => "example/inbox#13" }]
    status, result, = run_adapter(poll_request(items), routes)
    assert_equal 0, status
    assert_equal({ KEY => 4, "r-77c0:4@example/app" => 1 }, result["signals"].map { |s| s["key"] }.tally)
    hubot = result["signals"].find { |s| s["key"] == "r-77c0:4@example/app" }
    assert_equal ["3001", "hubot", "#{other}#issuecomment-3001"], hubot.values_at("id", "author", "url")
  end

  def test_poll_with_no_items_calls_nothing
    status, result, _, calls = run_adapter(poll_request([]), [])
    assert_equal [0, { "signals" => [] }], [status, result]
    assert_empty calls
  end

  def test_an_issue_that_cannot_be_read_is_an_error_naming_it_and_the_others_are_reported
    unread = { "r-1:1@acme/storefront" => "example/inbox#13", "r-2:1@acme/storefront" => "nonsense",
               "r-3:1@acme/storefront" => "example/inbox#14", "r-4:1@acme/storefront" => "example/inbox#15" }
    routes = thread_routes + [
      { "argv" => ["api", "repos/example/inbox/issues/13/comments"], "stderr" => "gh: Not Found (HTTP 404)\n", "exit" => 1 },
      { "argv" => ["api", "repos/example/inbox/issues/14/comments"],
        "stdout" => JSON.generate([[gh_comment(3001, "hi", "2026-12-10T12:00:00Z", plus_one: 1)]]) },
      { "argv" => ["api", "repos/example/inbox/issues/comments/3001/reactions"], "stderr" => "HTTP 502\n", "exit" => 1 },
      { "argv" => ["api", "repos/example/inbox/issues/15/comments"], "stdout" => "<html>" },
      { "argv" => ["api", "repos/example/inbox/issues/13"], "stderr" => "gh: Not Found (HTTP 404)\n", "exit" => 1 },
      { "argv" => ["api", "repos/example/inbox/issues/14"], "stdout" => "{}" },
      { "argv" => ["api", "repos/example/inbox/issues/15"], "stdout" => "{}" }
    ]
    items = unread.map { |key, ref| { "key" => key, "ref" => ref } }
    status, result, err, = run_adapter(poll_request([items[0], { "key" => KEY, "ref" => "example/inbox#12" }, *items.drop(1)]), routes)
    assert_equal [0, ""], [status, err]
    assert_equal [KEY], result["signals"].map { |s| s["key"] }.uniq, "nothing of an item half read"
    assert_equal({ "r-1:1@acme/storefront" => "example/inbox#13: gh: exit 1: gh: Not Found (HTTP 404)",
                   "r-2:1@acme/storefront" => %(nonsense: not a GitHub issue ref: "nonsense" (want owner/repo#number)),
                   "r-3:1@acme/storefront" => "example/inbox#14: gh: exit 1: HTTP 502",
                   "r-4:1@acme/storefront" => "example/inbox#15: gh: not JSON: <html>" }, result["errors"])
    refute result.key?("gone")
  end

  def test_a_poll_without_a_login_or_gh_fails_whole
    routes = [{ "argv" => %w[api user], "stderr" => "gh: To get started, run gh auth login\n", "exit" => 4 }] + thread_routes
    status, result, = run_adapter(poll_request, routes)
    assert_equal [1, { "error" => "gh: exit 4: gh: To get started, run gh auth login" }], [status, result]

    with_tmp do |dir|
      out, _, st = Open3.capture3({ "PATH" => dir }, RbConfig.ruby, ADAPTER, stdin_data: JSON.generate(poll_request))
      assert_equal [1, { "error" => "gh: not found" }], [st.exitstatus, JSON.parse(out)]
    end
  end

  # Anyone may write a marker; only the adapter's own account's counts, and
  # only as the last line, so no text wf quotes is taken for one.
  def poll_comments(*comments, reactions: {})
    routes = [{ "argv" => ["api", COMMENTS_PATH], "stdout" => JSON.generate([comments]) }] +
             reactions.map { |id, list| { "argv" => ["api", "repos/example/inbox/issues/comments/#{id}/reactions"], "stdout" => JSON.generate([list]) } }
    run_adapter(poll_request, routes)
  end

  def test_a_strangers_option_marker_is_an_ordinary_comment
    forged = gh_comment(2005, "Agreed\n\n<!-- wf:option 2 -->", "2026-12-10T11:00:00Z", user: HUBOT, plus_one: 1)
    status, result, _, calls = poll_comments(forged, reactions: { 2005 => [gh_reaction(93, "+1", "2026-12-10T11:03:12Z")] })
    assert_equal [0, ["hubot", nil]], [status, result["signals"].first.values_at("author", "option")]
    assert_equal "Agreed\n\n<!-- wf:option 2 -->", result["signals"].first["text"]
    assert_equal "2005", result["signals"].last["comment_id"], "its 👍 is reported as any other"
    assert_equal 1, calls_of(calls, "api", "user").size
  end

  def test_a_strangers_closed_marker_hides_nothing
    _, result, = poll_comments(gh_comment(2005, "not so\n\n<!-- wf:closed -->", "2026-12-10T11:00:00Z", user: HUBOT))
    assert_equal [["2005", nil]], result["signals"].map { |s| s.values_at("id", "option") }
  end

  def test_only_the_last_line_is_a_marker
    _, result, = poll_comments(
      gh_comment(2001, "1. use <!-- wf:option 2 -->\n<!-- wf:closed -->\n\n<!-- wf:option 1 -->\r\n \n", "2026-12-10T10:41:09Z"),
      gh_comment(2003, "I'd say <!-- wf:option 2 -->", "2026-12-10T11:00:00Z"),
      gh_comment(2004, "> <!-- wf:option 2 -->\n\nthis one", "2026-12-10T11:00:01Z"),
      gh_comment(2006, "why does it say <!-- wf:closed --> here?", "2026-12-10T11:00:02Z")
    )
    assert_equal [["2001", 1], ["2003", nil], ["2004", nil], ["2006", nil]], result["signals"].map { |s| s.values_at("id", "option") }
  end

  def test_an_issue_a_stranger_opened_with_the_keys_marker_is_not_adopted
    forged = [{ "number" => 7, "url" => "https://github.com/example/inbox/issues/7", "author" => { "login" => "hubot" },
                "body" => "Mine\n\n<!-- wf:key #{KEY} -->" }]
    quoted = [{ "number" => 8, "url" => "https://github.com/example/inbox/issues/8", "author" => { "login" => "octocat" },
                "body" => "Why <!-- wf:key #{KEY} -->?\n\n<!-- wf:key r-1:1@acme/storefront -->" }]
    [forged, quoted].each do |found|
      routes = [{ "argv" => %w[issue list], "stdout" => JSON.generate(found) }] + fresh_routes
      _, result, _, calls = run_adapter(forward_request, routes)
      assert_equal "example/inbox#12", result["ref"]
      assert_equal 1, calls_of(calls, "issue", "create").size
    end
  end

  def test_a_strangers_option_marker_does_not_stand_in_for_a_missing_option_comment
    found = [{ "number" => 12, "url" => URL, "author" => { "login" => "octocat" }, "body" => "Tabs?\n\n<!-- wf:key #{KEY} -->" }]
    comments = [{ "id" => 2001, "user" => OCTOCAT, "body" => "1. Spaces\n\n<!-- wf:option 1 -->" },
                { "id" => 2002, "user" => HUBOT, "body" => "2. Tabs\n\n<!-- wf:option 2 -->" }]
    routes = [{ "argv" => %w[issue list], "stdout" => JSON.generate(found) },
              { "argv" => ["api", COMMENTS_PATH], "stdout" => JSON.generate([comments]) }] + fresh_routes
    _, _, _, calls = run_adapter(forward_request, routes)
    assert_equal ["2. Tabs\n\n<!-- wf:option 2 -->"], calls_of(calls, "issue", "comment").map { |c| flag(c, "--body-file") }
  end

  # A deleted issue answers 410 Gone, and only when the login can read its
  # repository; so do a repository's issues once they are turned off.
  ISSUE_PATH = "repos/example/inbox/issues/12"
  GONE = { "stderr" => "gh: This issue was deleted (HTTP 410)\n", "exit" => 1 }.freeze

  def gone_routes(has_issues: true)
    [{ "argv" => ["api", COMMENTS_PATH], **GONE }, { "argv" => ["api", ISSUE_PATH], **GONE },
     { "argv" => ["api", "repos/example/inbox"], "stdout" => JSON.generate("has_issues" => has_issues) },
     { "argv" => %w[issue comment], "exit" => 1,
       "stderr" => "GraphQL: Could not resolve to an issue or pull request with the number of 12. (repository.issue)\n" }]
  end

  def test_poll_reports_a_deleted_issue_as_gone_and_reads_the_others
    other = "https://github.com/example/inbox/issues/13"
    routes = gone_routes + [
      { "argv" => ["api", "repos/example/inbox/issues/13/comments"],
        "stdout" => JSON.generate([[gh_comment(3001, "ship it", "2026-12-10T12:00:00Z", issue: other)]]) }
    ]
    items = [{ "key" => KEY, "ref" => "example/inbox#12" }, { "key" => "r-77c0:4@example/app", "ref" => "example/inbox#13" }]
    status, result, = run_adapter(poll_request(items), routes)
    assert_equal [0, [KEY], ["3001"]], [status, result["gone"], result["signals"].map { |s| s["id"] }]
  end

  def test_close_of_a_deleted_issue_says_it_is_gone
    status, result, _, calls = run_adapter(close_request, gone_routes)
    assert_equal [0, { "gone" => true }], [status, result]
    assert_empty calls_of(calls, "issue", "close")
  end

  def test_a_repository_whose_issues_are_turned_off_is_an_error_not_gone
    routes = gone_routes(has_issues: false)
    status, result, = run_adapter(poll_request, routes)
    assert_equal [0, { "signals" => [], "errors" => { KEY => "example/inbox#12: gh: exit 1: gh: This issue was deleted (HTTP 410)" } }],
                 [status, result]
    status, result, = run_adapter(close_request, routes)
    assert_equal 1, status
    assert_match(/Could not resolve/, result["error"])
  end

  # 404 is also a repository the login can't see; what can't be told is no deletion.
  def test_only_410_is_gone
    ["gh: Not Found (HTTP 404)", "gh: Server Error (HTTP 502)", "dial tcp: lookup api.github.com: no such host"].each do |said|
      routes = gone_routes.map { |r| r["argv"].first == "api" && r["exit"] ? r.merge("stderr" => "#{said}\n") : r }
      _, result, = run_adapter(poll_request, routes)
      assert_equal({ "signals" => [], "errors" => { KEY => "example/inbox#12: gh: exit 1: #{said}" } }, result)
      status, result, = run_adapter(close_request, routes)
      assert_equal [1, true], [status, result.key?("error")]
    end
    routes = gone_routes.reject { |r| r["argv"] == ["api", "repos/example/inbox"] }
    assert_match(/HTTP 410/, run_adapter(poll_request, routes)[1]["errors"][KEY])
  end

  def test_a_ref_that_is_not_repo_hash_number_is_an_error
    status, result, _, calls = run_adapter(close_request(ref: "example/inbox"), fresh_routes)
    assert_equal [1, { "error" => %(not a GitHub issue ref: "example/inbox" (want owner/repo#number)) }],
                 [status, result]
    assert_empty calls
  end

  # Version 2: an owner step (trust-and-step-hooks 05).
  STEP = "Ship it?"

  def item_request(body: [{ "text" => STEP }], choices: %w[approve reject], title: STEP, **more)
    { "protocol" => 2, "verb" => "forward", "hook" => { "name" => "github", "settings" => SETTINGS },
      "item" => { "kind" => "step", "key" => KEY, "project" => "acme/storefront", "title" => title, "body" => body,
                  "choices" => choices.map { |c| { "label" => c } } }.merge(more.transform_keys(&:to_s)) }
  end

  # The bodies a forward posted: the issue's, then each comment's, in order.
  def posted(calls) = calls.select { |c| %w[create comment].include?(c[1]) && c[0] == "issue" }.map { |c| flag(c, "--body-file") }
  def markers(bodies) = bodies.map { |b| b.lines.last }

  def found_issue(body: "Ship it?\n\n<!-- wf:key #{KEY} -->")
    { "argv" => %w[issue list], "stdout" => JSON.generate([{ "number" => 12, "url" => URL, "author" => { "login" => "octocat" }, "body" => body }]) }
  end

  def thread(*bodies, user: OCTOCAT)
    { "argv" => ["api", COMMENTS_PATH], "stdout" => JSON.generate([bodies.map.with_index(2001) { |b, id| gh_comment(id, b, "2026-12-11T10:41:09Z", user: user) }]) }
  end

  # A report of so many posts, more or less.
  def long_report(posts) = (1..posts * 600).map { |n| "line #{n} #{"x" * 90}\n" }.join

  def test_a_step_opens_an_issue_with_a_comment_per_exit
    body = [{ "text" => "**Ship it?**\n\nSee the report." }, { "literal" => "all green\n" }, { "text" => "run r-3f2a" }]
    status, result, err, calls = run_adapter(item_request(body: body), fresh_routes)
    assert_equal [0, "", "example/inbox#12", URL], [status, err, result["ref"], result["url"]]
    assert_equal ["item", "option 1", "option 2"], result["posts"]&.keys
    assert_equal 3, result["posts"].values.grep(/\A\h{64}\z/).uniq.size
    create = created(calls)
    assert_equal ["example/inbox", STEP, ["wf", "wf:acme/storefront"]], [flag(create, "--repo"), flag(create, "--title"), flags(create, "--label")]
    assert_equal ["**Ship it?**\n\nSee the report.\n\n```\nall green\n```\n\nrun r-3f2a\n\n<!-- wf:key #{KEY} -->",
                  "1. approve\n\n<!-- wf:option 1 -->", "2. reject\n\n<!-- wf:option 2 -->"], posted(calls)
    assert_equal [%w[issue list], %w[label list], %w[label create], %w[issue create], %w[issue comment],
                  %w[issue comment], %w[api graphql], %w[api user]], calls.map { |c| c.first(2) }
    assert_equal "A question from a wf agent", flag(calls_of(run_adapter(item_request, fresh_routes(labels: []))[3], "label", "create").first, "--description")
  end

  def test_a_steps_title_is_cut_and_an_unmapped_project_has_no_repo
    _, _, _, calls = run_adapter(item_request(title: "x" * 100), fresh_routes)
    assert_equal "#{"x" * 79}…", flag(created(calls), "--title")
    assert_equal [0, { "error" => "no repo for example/app" }, "", []], run_adapter(item_request(project: "example/app"), fresh_routes)
  end

  def test_a_long_step_continues_in_comments_before_its_exits
    [long_report(3), long_report(3).gsub("x", "👍")].each do |report|
      _, result, _, calls = run_adapter(item_request(body: [{ "text" => STEP }, { "literal" => report }, { "text" => "The end." }]), fresh_routes)
      assert_equal "example/inbox#12", result["ref"]
      bodies = posted(calls)
      parts = bodies.size - 3
      assert_operator parts, :>=, 2
      assert_equal ["<!-- wf:key #{KEY} -->", *(2..parts + 1).map { |n| "<!-- wf:part #{n} -->" },
                    "<!-- wf:option 1 -->", "<!-- wf:option 2 -->"], markers(bodies)
      bodies.each { |b| assert_operator b.length, :<=, 65_536 }
      bodies.each { |b| assert_operator b.bytesize, :<, 128 * 1024 }
      assert_equal report, bodies.flat_map { |b| b.scan(/^```\n(.*?)^```$/m) }.join, "all of it, once"
      assert_includes bodies[0], "Continues in the next #{parts} comments."
      assert bodies[1].start_with?("Part 2 of #{parts + 1}\n\n```\n")
      assert bodies[parts].end_with?("The end.\n\n<!-- wf:part #{parts + 1} -->")
      refute_includes bodies.join, "…"
    end
  end

  def test_a_step_of_more_than_ten_posts_is_too_long_and_posts_nothing
    status, result, _, calls = run_adapter(item_request(body: [{ "literal" => long_report(11) }]), fresh_routes)
    assert_equal [0, { "too_long" => true }, []], [status, result, calls]
  end

  def test_an_exit_too_long_to_show_whole_posts_nothing
    status, result, _, calls = run_adapter(item_request(choices: ["approve", "x" * 65_536]), fresh_routes)
    assert_equal [0, { "too_long" => true }, []], [status, result, calls]
  end

  def test_a_step_that_just_fits_takes_one_post
    room = 65_536 - "\n\n<!-- wf:key #{KEY} -->".length
    sizes = [room, room + 1].map { |n| posted(run_adapter(item_request(body: [{ "text" => "x" * n }], choices: []), fresh_routes)[3]).map(&:length) }
    assert_equal [[65_536], 2], [sizes[0], sizes[1].size]
  end

  def test_a_forward_cut_short_posts_only_the_missing_parts_and_exits
    request = item_request(body: [{ "literal" => long_report(3) }])
    whole = posted(run_adapter(request, fresh_routes)[3])
    first, *comments = whole
    kept = comments.reject { |b| b.end_with?("<!-- wf:part 3 -->") || b.end_with?("<!-- wf:option 2 -->") }
    _, result, _, calls = run_adapter(request, there(first, *kept))
    assert_equal ["example/inbox#12", URL], result.values_at("ref", "url")
    assert_equal ["item", "option 1", "option 2", "part 2", "part 3"], result["posts"]&.keys&.sort
    assert_empty calls_of(calls, "issue", "create")
    assert_equal comments - kept, posted(calls)
    assert_equal ["<!-- wf:part 3 -->", "<!-- wf:option 2 -->"], markers(posted(calls))

    assert_empty posted(run_adapter(request, there(first, *comments))[3])
    strangers = posted(run_adapter(request, [found_issue(body: first), thread(*comments, user: HUBOT), *fresh_routes])[3])
    assert_equal comments, strangers, "somebody else's markers stand in for nothing"
  end

  # The key's issue may be another form of the step: a short one posted as too
  # long, or one somebody edited. It gets nothing of this one.
  def test_an_issue_that_says_something_else_is_not_completed
    whole = item_request(body: [{ "literal" => long_report(2) }])
    short = item_request(body: [{ "text" => "This is too long to show here." }], choices: [])
    other = { "error" => "example/inbox#12 is already there for this, but says something else", "ref" => "example/inbox#12", "url" => URL }
    posts = [whole, short].to_h { |r| [r, posted(run_adapter(r, fresh_routes)[3])] }
    first, *comments = posts[whole]
    { "the short one" => [whole, posts[short]], "the whole one" => [short, posts[whole]],
      "an edited body" => [whole, [first.sub("line 3 ", "line 4 "), *comments]],
      "an edited part" => [whole, [first, comments.first.sub("xxx", "yyy")]],
      "an edited exit" => [whole, [first, "1. reject\n\n<!-- wf:option 1 -->"]] }.each do |what, (request, (body, *rest))|
      status, result, _, calls = run_adapter(request, [found_issue(body: body), thread(*rest), *fresh_routes])
      assert_equal [0, other, []], [status, result, posted(calls)], what
    end

    # Its line ends, and blanks around it, may be the service's own.
    _, result, _, calls = run_adapter(whole, there("#{first.gsub("\n", "\r\n")}\n", *comments))
    assert_equal ["example/inbox#12", nil, []], [result["ref"], result["error"], posted(calls)]
  end

  # What a 👍 on an exit would answer must be what was sent (PROTOCOL.md, posts).
  def test_a_step_that_does_not_read_as_it_was_sent_is_not_out
    body, *exits = posted(run_adapter(item_request, fresh_routes)[3])
    edited = "2026-12-11T10:42:00Z"
    one, two = exits.map.with_index(1) { |exit, n| gql_comment(n, exit) }
    { "an exit edited" => [[one, gql_comment(2, exits.last.sub("reject", "approve"))], {}],
      "an exit edited and put back" => [[gql_comment(1, exits.first, edited: edited), two], {}],
      "an exit hidden" => [[gql_comment(1, exits.first, minimized: true), two], {}],
      "an exit deleted" => [[two], {}],
      "an exit twice" => [[one, two, gql_comment(3, exits.last)], {}],
      "its body edited" => [[one, two], { lastEditedAt: edited }] }.each do |what, (comments, issue)|
      status, result, = run_adapter(item_request, [found_issue(body: body), thread(*exits), reading(comments, title: STEP, body: body, **issue)])
      assert_equal [0, NOT_AS_SENT], [status, result], what
    end
  end

  # Its posts, where the poll asks for them: its exits' comments among them.
  def test_a_poll_says_what_a_steps_posts_say_now
    body, *exits = posted(run_adapter(item_request, fresh_routes)[3])
    poll = lambda do |*comments, asked: { "posts" => true }|
      item = { "key" => KEY, "ref" => "example/inbox#12", "kind" => "step", **asked }
      run_adapter(poll_request([item]).merge("protocol" => 2),
                  [thread(*exits), reading(comments, title: STEP, body: body)]).values_at(1, 3)
    end
    all = exits.map.with_index(1) { |exit, n| gql_comment(n, exit) }
    said, calls = poll.(*all)
    sent = said["posts"][KEY]
    assert_equal ["item", "option 1", "option 2"], sent.keys
    assert_equal [1, 2], said["signals"].map { |s| s["option"] }
    assert_equal %w[api graphql], calls.last.first(2), "read after the 👍s, so no change before one is missed"

    swapped, = poll.(gql_comment(1, exits.first.sub("option 1", "option 2")), all.last)
    assert_equal %w[item], swapped["posts"][KEY].select { |name, says| sent[name] == says }.keys
    reworded, = poll.(gql_comment(1, exits.first.sub("approve", "reject")), all.last, gql_comment(9, "mine", user: "hubot"))
    assert_equal ["option 1"], sent.keys.reject { |name| sent[name] == reworded["posts"][KEY][name] }

    unasked, calls = poll.(*all, asked: {})
    assert_equal [nil, []], [unasked["posts"], calls_of(calls, "api", "graphql")]
  end

  def test_no_exit_is_posted_after_a_part_that_could_not_be
    failing = { "argv" => %w[issue comment], "stderr" => "HTTP 502\n", "exit" => 1 }
    status, result, _, calls = run_adapter(item_request(body: [{ "literal" => long_report(3) }]), [failing, *fresh_routes])
    assert_equal [1, { "error" => "gh: exit 1: HTTP 502", "ref" => "example/inbox#12", "url" => URL }], [status, result]
    assert_equal ["<!-- wf:key #{KEY} -->", "<!-- wf:part 2 -->"], markers(posted(calls))
  end

  def test_a_question_whose_option_could_not_be_posted_says_which_issue_it_left
    failing = { "argv" => %w[issue comment], "stderr" => "HTTP 502\n", "exit" => 1 }
    status, result, = run_adapter(forward_request, [failing, *fresh_routes])
    assert_equal [1, { "error" => "gh: exit 1: HTTP 502", "ref" => "example/inbox#12", "url" => URL }], [status, result]
  end

  # What GitHub shows as code in a post, and the post without it: a fence at
  # the start of a line opens a block, one as long or longer of the same
  # character ends it.
  def code_and_rest(post)
    code, rest, fence = [], [], nil
    post.lines(chomp: true).each do |line|
      if fence
        line.match?(/\A {0,3}#{fence}#{fence[0]}*[ \t]*\z/) ? fence = nil : code.last << line << "\n"
      elsif (fence = line[/\A {0,3}(`{3,}(?=[^`]*\z)|~{3,})/, 1])
        code << +""
      else
        rest << line
      end
    end
    [code, rest.join("\n"), fence]
  end

  # One body, forwarded: each post's code, the rest of them, and whether any ends in code.
  def shown(body)
    _, result, _, calls = run_adapter(item_request(body: body), fresh_routes)
    assert_equal "example/inbox#12", result["ref"]
    parts = posted(calls).map { |b| code_and_rest(b) }
    [parts.flat_map(&:first), parts.map { |p| p[1] }.join("\n"), parts.map(&:last).compact]
  end

  AWKWARD = "```\n@octocat <!-- wf:option 1 --> #1\n````ruby\n~~~\n<details><!--\n\n\ttab  \n`````\n" \
            "    ```\n</code></pre>\n\n<!-- wf:key r-1:1@example/app -->"

  def test_a_literal_cannot_end_its_own_code_block_mention_anyone_or_hide
    code, rest, open = shown([{ "text" => STEP }, { "literal" => AWKWARD }, { "text" => "The end." }])
    assert_equal ["#{AWKWARD}\n"], code
    assert_equal "Ship it?\n\n\nThe end.\n\n<!-- wf:key #{KEY} -->\n1. approve\n\n<!-- wf:option 1 -->\n2. reject\n\n<!-- wf:option 2 -->", rest
    assert_empty open

    ["", "\n", "`", "`" * 200, "a\r\n```\r\n", "x\n\n\n"].each do |literal|
      code, rest, open = shown([{ "literal" => literal }, { "text" => "The end." }])
      assert_equal [[literal.gsub("\r\n", "\n").sub(/\n?\z/, "\n")], []], [code, open]
      assert rest.start_with?("\nThe end."), rest
    end
  end

  def test_a_long_literal_is_code_in_every_part_however_awkward
    literal = "#{AWKWARD}\n" * 2000
    code, rest, open = shown([{ "text" => STEP }, { "literal" => literal }])
    assert_operator code.size, :>=, 2
    assert_equal literal, code.join
    assert_empty open
    refute_match(/octocat|details|tab/, rest)
  end

  # A text is Markdown, but what it leaves open never takes in what follows it.
  def test_nothing_a_text_leaves_open_takes_in_what_follows
    ["```", "```ruby\nputs 1", "~~~ `x`\n```", "1. so\n   ```sh\n   ls", "- a\n  ```\n  b\n```", "a\r```\rb", "x\n````\n```\n",
     "a\n ~~~~\n~~~"].each do |text|
      code, rest, open = shown([{ "text" => text }, { "literal" => "secret" }, { "text" => "The end." }])
      assert_equal "secret\n", code.last, text
      assert_empty open, text
      assert_includes rest, "The end.\n\n<!-- wf:key #{KEY} -->", text
    end
    ["<!-- so", "<pre>", "<template>", "x <details>", "\\<textarea>", "<?php", "<![CDATA[", "</li>"].each do |text|
      _, rest, = shown([{ "text" => text }, { "literal" => "secret" }])
      assert_equal text.sub("<", "&lt;"), rest[/\A.*/], text
    end
    assert_includes shown([{ "text" => "a < b <https://example.com> <3" }])[1], "a < b <https://example.com> <3"
  end

  def test_a_texts_code_stays_code_as_it_was
    _, _, _, calls = run_adapter(item_request(body: [{ "text" => "Merge this?\n\n~~~diff\n-a <b>\n\n+```\n~~~\nOr:\n  ``` ruby x\n    one\n  ```" }], choices: []), fresh_routes)
    assert_equal ["Merge this?\n\n````diff\n-a <b>\n\n+```\n````\n\nOr:\n\n```ruby\n  one\n```\n\n<!-- wf:key #{KEY} -->"], posted(calls)
  end

  def test_a_text_cut_inside_a_fence_is_code_in_both_parts
    lines = (1..3000).map { |n| "puts #{n} # <b> @octocat #{"x" * 30}\n" }.join
    code, rest, open = shown([{ "text" => "Ship it?\n\n```ruby\n#{lines}```\n\nWell?" }, { "literal" => "secret" }])
    assert_operator code.size, :>, 2
    assert_equal "#{lines}secret\n", code.join
    assert_empty open
    refute_match(/octocat/, rest)
    assert_match(/Well\?/, rest)
  end

  # Cut mid-line, a part may start with what was not the start of a line.
  def test_an_overlong_line_of_a_text_opens_nothing_where_it_is_cut
    ["```", "~~~", "<!--"].each do |opener|
      [0, 1, 2].each do |shift|
        code, rest, open = shown([{ "text" => "#{"-" * shift}#{"#{opener} " * 30_000}" }, { "literal" => "secret" }])
        assert_equal ["secret\n"], code.last(1)
        assert_empty open
        refute_match(/^ {0,3}<!--(?! wf:)/, rest)
      end
    end
  end

  def test_a_steps_part_comments_are_not_reported
    part = gh_comment(2001, "Part 2 of 2\n\n<!-- wf:part 2 -->", "2026-12-11T10:41:09Z", plus_one: 1)
    comments = [part, gh_comment(2002, "1. approve\n\n<!-- wf:option 1 -->", "2026-12-11T10:41:10Z"),
                gh_comment(2003, "mine\n\n<!-- wf:part 3 -->", "2026-12-11T10:41:11Z", user: HUBOT),
                gh_comment(2004, "Answered.\n\n<!-- wf:closed -->", "2026-12-11T10:41:12Z")]
    routes = [{ "argv" => ["api", COMMENTS_PATH], "stdout" => JSON.generate([comments]) }]
    item = { "key" => KEY, "ref" => "example/inbox#12", "kind" => "step" }
    status, result, = run_adapter(poll_request([item]).merge("protocol" => 2), routes)
    assert_equal [0, [["2002", 1], ["2003", nil]]], [status, result["signals"].map { |s| s.values_at("id", "option") }]
  end

  def test_a_version_2_poll_reports_a_question_as_before
    was, now = [1, 2].map { |v| run_adapter(poll_request.merge("protocol" => v), thread_routes) }
    assert_equal was, now
  end

  def test_a_step_is_closed_as_a_question_is
    was, now = [1, 2].map { |v| run_adapter(close_request.merge("protocol" => v), fresh_routes) }
    assert_equal was, now
  end

  # A trust request (trust-and-step-hooks 16).
  REACT = "React here\n\n👍 trust this workflow and start every run waiting on it\n👎 decline"
  REACT_POST = "#{REACT}\n\n<!-- wf:react -->"
  PRIVATE = { "argv" => ["api", "repos/example/inbox"], "stdout" => JSON.generate("private" => true, "visibility" => "private") }.freeze
  PUBLIC = { "argv" => ["api", "repos/example/inbox"], "stdout" => JSON.generate("private" => false, "visibility" => "public") }.freeze
  IS_PUBLIC = 'example/inbox is public; trust requests go there only with public_trust = "yes"'
  NOT_AS_SENT = { "error" => "example/inbox#12 doesn't read as it was sent", "ref" => "example/inbox#12", "url" => URL }.freeze
  SAYS_ELSE = { "error" => "example/inbox#12 is already there for this, but says something else", "ref" => "example/inbox#12", "url" => URL }.freeze

  def trust_request(body: [{ "text" => "Trust this workflow?" }, { "literal" => "puts 1\n" }], react: REACT, settings: {}, **more)
    more = { react: react, **more } if react
    request = item_request(kind: "trust", choices: [], body: body, title: "Trust and run fix? (acme/storefront)", **more)
    request.merge("hook" => { "name" => "github", "settings" => SETTINGS.merge(settings) })
  end

  def add_request(body: [{ "text" => "Also waiting:" }, { "literal" => "workflow   fix" }], id: "w-2", settings: {})
    { "protocol" => 2, "verb" => "add", "hook" => { "name" => "github", "settings" => SETTINGS.merge(settings) },
      "item" => { "key" => KEY, "ref" => "example/inbox#12" }, "add" => { "id" => id, "body" => body } }
  end

  # The issue as GraphQL reads it: what the stub's calls posted, after these.
  def reading(comments = [], **issue) = { "argv" => %w[api graphql], "thread" => { **issue.transform_keys(&:to_s), "comments" => comments } }

  def gql_comment(id, body, edited: nil, minimized: false, user: "octocat")
    { "id" => "IC_#{id}", "body" => body, "lastEditedAt" => edited, "isMinimized" => minimized, "author" => user && { "login" => user } }
  end

  def trust_routes = [PRIVATE, reading, *fresh_routes]

  # The bodies of a trust request as it is posted.
  def whole(request) = posted(run_adapter(request, trust_routes)[3])

  # An issue there already, to REST and to GraphQL, with comments.
  def there(body, *comments, **fields)
    [PRIVATE, found_issue(body: body), thread(*comments),
     reading(comments.map.with_index(2001) { |b, id| gql_comment(id, b) }, title: "Trust", body: body, **fields), *fresh_routes]
  end

  def test_a_trust_request_is_posted_whole_with_the_react_comment_last
    status, result, err, calls = run_adapter(trust_request(body: [{ "text" => "Trust?" }, { "literal" => long_report(3) }]), trust_routes)
    assert_equal [0, "", "example/inbox#12", URL], [status, err, result["ref"], result["url"]]
    bodies = posted(calls)
    parts = (2..bodies.size - 1).map { |n| "part #{n}" }
    assert_operator parts.size, :>=, 2
    assert_equal ["<!-- wf:key #{KEY} -->", *parts.map { |p| "<!-- wf:#{p} -->" }, "<!-- wf:react -->"], markers(bodies)
    assert_equal REACT_POST, bodies.last
    assert_equal [["item", *parts, "react"], parts.size + 1], [result["posts"].keys, result["parts"]]
    assert_equal bodies.size, result["posts"].values.grep(/\A\h{64}\z/).uniq.size
    assert_operator calls.index(calls_of(calls, "api", "graphql").first), :>, calls.rindex { |c| c.first(2) == %w[issue comment] }
  end

  def test_one_too_long_posts_nothing_and_its_short_form_has_no_posts_to_check
    status, result, _, calls = run_adapter(trust_request(body: [{ "literal" => long_report(11) }]), trust_routes)
    assert_equal [0, { "too_long" => true }, []], [status, result, calls]
    status, result, _, calls = run_adapter(trust_request(react: nil), trust_routes)
    assert_equal [0, { "ref" => "example/inbox#12", "url" => URL }, 1], [status, result, posted(calls).size]
  end

  def test_a_repair_posts_no_react_comment_while_a_part_is_missing
    request = trust_request(body: [{ "literal" => long_report(3) }])
    first, *comments = whole(request)
    _, result, _, calls = run_adapter(request, there(first, comments.first))
    assert_equal comments.drop(1), posted(calls), "what's missing, the react comment last"
    assert_equal ["item", *(2..comments.size).map { |n| "part #{n}" }, "react"], result["posts"].keys

    failing = { "argv" => %w[issue comment], "stderr" => "HTTP 502\n", "exit" => 1 }
    _, result, _, calls = run_adapter(request, [failing, *there(first, comments.first)])
    assert_equal ["gh: exit 1: HTTP 502", ["<!-- wf:part 3 -->"]], [result["error"], markers(posted(calls))]

    # What was on the react comment may have been said without the part.
    status, result, _, calls = run_adapter(request, there(first, *comments.drop(1)))
    assert_equal [0, SAYS_ELSE, []], [status, result, posted(calls)]
  end

  def test_a_trust_request_that_is_all_there_is_found_again
    request = trust_request
    _, result, _, calls = run_adapter(request, there(*whole(request)))
    assert_equal ["example/inbox#12", %w[item react], []], [result["ref"], result["posts"]&.keys, posted(calls)]
  end

  def test_a_found_trust_request_with_another_react_comment_is_not_completed
    request = trust_request
    status, result, _, calls = run_adapter(request, there(whole(request).first, "React here\n\n👍 yes\n\n<!-- wf:react -->"))
    assert_equal [0, SAYS_ELSE, []], [status, result, posted(calls)]
  end

  # What people would approve must be what was sent, so one changed before it
  # was all out never is out.
  def test_a_request_that_does_not_read_as_it_was_sent_is_not_out
    request = trust_request
    body, react = whole(request)
    edited = "2026-12-11T10:42:00Z"
    { "edited and put back" => [[gql_comment(1, react, edited: edited)], {}],
      "minimized" => [[gql_comment(1, react, minimized: true)], {}],
      "deleted" => [[], {}],
      "somebody else's" => [[gql_comment(1, react, user: "hubot")], {}],
      "nobody's" => [[gql_comment(1, react, user: nil)], {}],
      "there twice" => [[gql_comment(1, react), gql_comment(2, react)], {}],
      "says something else" => [[gql_comment(1, react.sub("trust", "burn"))], {}],
      "its body edited and put back" => [[gql_comment(1, react)], { lastEditedAt: edited }],
      "its body says something else" => [[gql_comment(1, react)], { body: body.sub("puts 1", "puts 2") }],
      "its title changed and put back" => [[gql_comment(1, react)], { renames: { "totalCount" => 2 } }] }.each do |what, (comments, issue)|
      routes = [PRIVATE, found_issue(body: body), thread(react), reading(comments, title: "Trust", body: body, **issue)]
      status, result, = run_adapter(request, routes)
      assert_equal [0, NOT_AS_SENT], [status, result], what
    end
  end

  def test_a_public_repository_is_refused_without_the_setting
    [trust_request, trust_request(react: nil), add_request].each do |request|
      status, result, err, calls = run_adapter(request, [PUBLIC, *trust_routes])
      assert_equal [0, { "error" => IS_PUBLIC }, "", [%w[api repos/example/inbox]]], [status, result, err, calls]
    end
  end

  def test_a_public_repository_with_public_trust_is_sent_to
    _, result, _, calls = run_adapter(trust_request(settings: { "public_trust" => "yes" }), [PUBLIC, *trust_routes])
    assert_equal ["example/inbox#12", 2], [result["ref"], posted(calls).size]
    ["no", "", "Yes", ["yes"]].each do |setting|
      [trust_request(settings: { "public_trust" => setting }), add_request(settings: { "public_trust" => setting })].each do |request|
        status, result, _, calls = run_adapter(request, trust_routes)
        assert_equal [0, { "error" => %(public_trust: unknown #{setting.inspect} (known: "yes")) }, []], [status, result, calls]
      end
    end
  end

  def test_visibility_that_cannot_be_read_is_refused
    [{ "stderr" => "HTTP 502\n", "exit" => 1 }, { "stdout" => "{}" }, { "stdout" => JSON.generate("visibility" => "odd") }].each do |said|
      [trust_request, add_request].each do |request|
        _, result, _, calls = run_adapter(request, [{ "argv" => ["api", "repos/example/inbox"], **said }, *trust_routes])
        assert_match(/HTTP 502|\Aexample\/inbox: can't tell whether it's public\z/, result["error"])
        assert_empty posted(calls)
      end
    end
  end

  def test_a_step_goes_to_a_public_repository
    [item_request, forward_request].each do |request|
      request["hook"]["settings"] = SETTINGS.merge("public_trust" => "odd")
      _, result, _, calls = run_adapter(request, [PUBLIC, *fresh_routes])
      assert_equal "example/inbox#12", result["ref"]
      assert_empty calls_of(calls, "api", "repos/example/inbox"), "not asked"
    end
  end

  ADDED = "Also waiting:\n\n```\nworkflow   fix\n```\n\n<!-- wf:added w-2 -->"

  def test_an_added_run_is_one_comment
    status, result, err, calls = run_adapter(add_request, [thread("somebody's"), *trust_routes])
    assert_equal [0, "", %w[posts parts], ["added w-2"], 1, [ADDED]], [status, err, result.keys, result["posts"].keys, result["parts"], posted(calls)]
    assert_equal ["12", "example/inbox"], calls_of(calls, "issue", "comment").map { |c| [c[2], flag(c, "--repo")] }.first

    _, again, _, calls = run_adapter(add_request, [PRIVATE, thread(ADDED), reading([gql_comment(1, ADDED)])])
    assert_equal [["added w-2"], []], [again["posts"].keys, posted(calls)], "posted once"
    other = run_adapter(add_request(id: "w-20"), [PRIVATE, thread(ADDED), reading([gql_comment(1, ADDED)]), *fresh_routes])
    assert_equal [["added w-20"], 1], [other[1]["posts"].keys, posted(other[3]).size], "another is another"
  end

  # What else is on the issue is for poll to compare: it may have been edited.
  def test_adding_a_run_says_nothing_of_the_other_posts
    seed = [gql_comment(1, REACT_POST, edited: "2026-12-11T10:42:00Z")]
    _, result, = run_adapter(add_request, [PRIVATE, thread(REACT_POST), reading(seed), *fresh_routes])
    assert_equal ["added w-2"], result["posts"].keys
  end

  def test_a_long_added_run_goes_on_in_comments_of_its_own
    _, result, _, calls = run_adapter(add_request(body: [{ "literal" => long_report(2) }]), [thread, *trust_routes])
    assert_operator posted(calls).size, :>=, 2
    names = ["added w-2", *(2..posted(calls).size).map { |n| "added w-2 part #{n}" }]
    assert_equal [names, names.size], [result["posts"].keys, result["parts"]]
    assert_equal names.map { |n| "<!-- wf:#{n} -->" }, markers(posted(calls))

    first, *rest = posted(calls)
    _, again, _, calls = run_adapter(add_request(body: [{ "literal" => long_report(2) }]),
                                     [PRIVATE, thread(first), reading([gql_comment(1, first)]), *fresh_routes])
    assert_equal [names, rest], [again["posts"].keys, posted(calls)]
    assert_equal [0, { "too_long" => true }], run_adapter(add_request(body: [{ "literal" => long_report(11) }]), trust_routes).first(2)
  end

  def test_an_added_run_that_does_not_read_as_it_was_sent_is_an_error
    edited = ADDED.sub("fix", "fxi")
    _, result, _, calls = run_adapter(add_request, [PRIVATE, thread(edited), reading([gql_comment(1, edited)]), *fresh_routes])
    assert_equal [SAYS_ELSE.slice("error"), []], [result, posted(calls)]
    _, result, = run_adapter(add_request, [PRIVATE, thread(ADDED), reading([gql_comment(1, ADDED, minimized: true)]), *fresh_routes])
    assert_equal NOT_AS_SENT.slice("error"), result
  end

  def test_adding_to_a_deleted_issue_says_it_is_gone
    private_repo = { "argv" => ["api", "repos/example/inbox"], "stdout" => JSON.generate("has_issues" => true, "visibility" => "private") }
    status, result, _, calls = run_adapter(add_request, [private_repo, *gone_routes])
    assert_equal [0, { "gone" => true }, []], [status, result, posted(calls)]
    failing = { "argv" => %w[api graphql], "stderr" => "HTTP 502\n", "exit" => 1 }
    issue = { "argv" => ["api", ISSUE_PATH], "stdout" => "{}" }
    status, result, = run_adapter(add_request, [failing, thread, issue, *trust_routes])
    assert_equal [1, { "error" => "gh: exit 1: HTTP 502" }], [status, result]
  end

  POSTS = { item: "Trust?\n\n<!-- wf:key #{KEY} -->", part: "Part 2 of 2\n\n<!-- wf:part 2 -->", react: REACT_POST, added: ADDED }.freeze

  # A trust request as polled: its comments to REST, and what its posts say to
  # GraphQL, as they are but for the changes.
  def poll_trust(comments = [], posts: {}, issue: {}, extra: [], routes: [], react: true)
    now = POSTS.merge(posts)
    nodes = now.except(:item).map.with_index(1) { |(_, post), n| post.is_a?(Hash) ? post : post && gql_comment(n, post) }.compact + extra
    item = { "key" => KEY, "ref" => "example/inbox#12", "kind" => "trust", **(react ? { "react" => true } : {}) }
    run_adapter(poll_request([item]).merge("protocol" => 2),
                [*routes, { "argv" => ["api", COMMENTS_PATH], "stdout" => JSON.generate([comments]) },
                 reading(nodes, title: "Trust", body: now[:item], **issue)])
  end

  def posts_of(...) = poll_trust(...)[1]["posts"]&.fetch(KEY)

  def test_reactions_on_the_react_comment_are_reported_with_their_times
    react = gh_comment(2003, REACT_POST, "2026-12-11T10:41:11Z", plus_one: 1, total: 3)
    react["reactions"]["-1"] = 1
    comments = [gh_comment(2001, POSTS[:part], "2026-12-11T10:41:10Z", plus_one: 1), react,
                gh_comment(2004, ADDED, "2026-12-11T10:41:12Z", plus_one: 1),
                gh_comment(2005, "why?", "2026-12-11T10:41:13Z", user: HUBOT).tap { |c| c["reactions"]["-1"] = 1 }]
    reactions = [gh_reaction(91, "+1", "2026-12-11T11:00:00Z"), gh_reaction(92, "-1", "2026-12-11T11:01:00Z", user: HUBOT),
                 gh_reaction(93, "heart", "2026-12-11T11:02:00Z")]
    routes = [{ "argv" => ["api", "repos/example/inbox/issues/comments/2003/reactions"], "stdout" => JSON.generate([reactions]) }]
    status, result, err, calls = poll_trust(comments, routes: routes)
    assert_equal [0, ""], [status, err]
    assert_equal [
      { "key" => KEY, "kind" => "comment", "id" => "2003", "author" => "octocat", "text" => REACT_POST, "at" => "2026-12-11T10:41:11Z",
        "url" => "#{URL}#issuecomment-2003", "option" => nil, "react" => true },
      { "key" => KEY, "kind" => "thumbs_up", "comment_id" => "2003", "by" => "octocat", "at" => "2026-12-11T11:00:00Z" },
      { "key" => KEY, "kind" => "thumbs_down", "comment_id" => "2003", "by" => "hubot", "at" => "2026-12-11T11:01:00Z" },
      { "key" => KEY, "kind" => "comment", "id" => "2005", "author" => "hubot", "text" => "why?", "at" => "2026-12-11T10:41:13Z",
        "url" => "#{URL}#issuecomment-2005", "option" => nil }
    ], result["signals"]
    assert_equal ["item", "part 2", "react", "added w-2"], result["posts"][KEY].keys
    assert_equal %w[api graphql], calls.last.first(2), "read after the 👍s, so no change before one is missed"
    assert_equal 1, calls_of(calls, "api", "graphql").size
  end

  def test_a_thumbs_down_alone_is_reported
    react = gh_comment(2003, REACT_POST, "2026-12-11T10:41:11Z").tap { |c| c["reactions"]["-1"] = 1 }
    routes = [{ "argv" => ["api", "repos/example/inbox/issues/comments/2003/reactions"],
                "stdout" => JSON.generate([[gh_reaction(92, "-1", "2026-12-11T11:01:00Z")]]) }]
    assert_equal %w[comment thumbs_down], poll_trust([react], routes: routes)[1]["signals"].map { |s| s["kind"] }
  end

  def test_somebody_elses_react_marker_is_nothing
    forged = gh_comment(2001, REACT_POST, "2026-12-11T10:41:10Z", user: HUBOT).tap { |c| c["reactions"]["-1"] = 1 }
    added = gh_comment(2002, ADDED, "2026-12-11T10:41:10Z", user: HUBOT)
    quoted = gh_comment(2003, "#{REACT_POST}\n\nsays who?", "2026-12-11T10:41:11Z")
    real = gh_comment(2004, REACT_POST, "2026-12-11T10:41:12Z")
    copy = gh_comment(2005, REACT_POST, "2026-12-11T10:41:13Z")
    status, result, = poll_trust([forged, added, quoted, real, copy])
    assert_equal 0, status
    assert_equal [["2001", nil], ["2002", nil], ["2003", nil], ["2004", true], ["2005", nil]],
                 result["signals"].map { |s| s.values_at("id", "react") }

    clean = posts_of
    assert_equal clean, posts_of(extra: [gql_comment(9, REACT_POST, user: "hubot"), gql_comment(8, REACT_POST, user: nil)])
    refute_equal clean["react"], posts_of(extra: [gql_comment(9, REACT_POST)])["react"], "a second one of wf's own is a change"
  end

  def test_an_item_without_a_react_comment_has_none
    _, result, _, calls = poll_trust([gh_comment(2003, REACT_POST, "2026-12-11T10:41:11Z")], react: false)
    assert_equal [nil, nil], [result["signals"].first["react"], result["posts"]]
    assert_empty calls_of(calls, "api", "graphql")
  end

  def test_an_edited_body_title_part_or_added_comment_changes_its_fingerprint
    clean = posts_of
    edited = "2026-12-11T11:00:00Z"
    { "item" => [{ posts: { item: POSTS[:item].sub("?", "!") } }, { issue: { title: "Other" } }, { issue: { lastEditedAt: edited } },
                 { issue: { renames: { "totalCount" => 2 } } }, { issue: { id: "I_13" } }],
      "part 2" => [{ posts: { part: POSTS[:part].sub("Part", "part") } }, { posts: { part: gql_comment(1, POSTS[:part], edited: edited) } },
                   { posts: { part: gql_comment(7, POSTS[:part]) } }],
      "react" => [{ posts: { react: gql_comment(2, REACT_POST, edited: edited) } }],
      "added w-2" => [{ posts: { added: ADDED.sub("fix", "fxi") } }, { posts: { added: gql_comment(3, ADDED, edited: edited) } }] }.each do |name, changes|
      changes.each do |change|
        now = posts_of(**change)
        assert_equal clean.except(name), now.except(name), change
        refute_equal clean[name], now.fetch(name), change
      end
    end
    assert_equal clean, posts_of(posts: POSTS.transform_values { |post| "#{post.gsub("\n", "\r\n")}\n" }), "its line ends are the service's"
  end

  # As one is that a restored backup has wf take for open.
  def test_a_closed_issue_or_one_with_wfs_closing_comment_is_said_to_be_closed
    closing = "Declined via github (octocat).\n\n<!-- wf:closed -->"
    closed = [{ issue: { state: "CLOSED" } }, { extra: [gql_comment(9, closing)] }, { extra: [gql_comment(9, closing, minimized: true)] }]
    closed.each { |change| assert_equal [KEY], poll_trust(**change)[1]["closed"], change }
    open = [{}, { extra: [gql_comment(9, closing, user: "hubot")] }, { issue: { state: "CLOSED" }, react: false }]
    open.each { |change| assert_nil poll_trust(**change)[1]["closed"], change }
  end

  def test_a_deleted_part_is_missing_from_posts
    gone = { "part 2" => { posts: { part: nil } }, "react" => { posts: { react: nil } }, "added w-2" => { posts: { added: nil } } }
    hidden = { "part 2" => { posts: { part: gql_comment(1, POSTS[:part], minimized: true) } } }
    not_wfs = { "part 2" => { posts: { part: gql_comment(1, POSTS[:part], user: "hubot") } }, "item" => { issue: { author: { "login" => "hubot" } } } }
    unmarked = { "item" => { posts: { item: "Trust?" } }, "react" => { posts: { react: REACT } } }
    clean = posts_of
    [gone, hidden, not_wfs, unmarked].each do |lot|
      lot.each { |name, change| assert_equal clean.except(name), posts_of(**change), [name, change] }
    end
  end

  def test_the_posts_on_every_page_are_read
    page = lambda do |*nodes|
      { "data" => { "repository" => { "issue" => { "id" => "I_12", "state" => "OPEN", "title" => "Trust", "body" => POSTS[:item], "author" => { "login" => "octocat" },
                                                   "comments" => { "nodes" => nodes } } } } }
    end
    route = { "argv" => %w[api graphql], "stdout" => JSON.generate([page.(gql_comment(1, POSTS[:part])), page.(gql_comment(2, REACT_POST))]) }
    _, result, _, calls = poll_trust(routes: [route])
    assert_equal ["item", "part 2", "react"], result["posts"][KEY].keys
    call = calls_of(calls, "api", "graphql").first
    assert_equal [true, true, "number=12"], [call.include?("--paginate"), call.include?("--slurp"), flag(call, "-F")]
    assert_equal ["owner=example", "name=inbox"], flags(call, "-f").first(2)
  end

  def test_an_issue_that_cannot_be_read_is_an_error_not_fewer_posts
    comments = [gh_comment(2003, REACT_POST, "2026-12-11T10:41:11Z", plus_one: 1)]
    thumb = { "argv" => ["api", "repos/example/inbox/issues/comments/2003/reactions"],
              "stdout" => JSON.generate([[gh_reaction(91, "+1", "2026-12-11T11:00:00Z")]]) }
    issue = { "argv" => ["api", ISSUE_PATH], "stdout" => "{}" }
    { { "stderr" => "HTTP 502\n", "exit" => 1 } => "gh: exit 1: HTTP 502", { "stdout" => "[]" } => "gh api graphql: no issue",
      { "stdout" => JSON.generate([{ "data" => { "repository" => { "issue" => nil } } }]) } => "gh api graphql: no issue",
      { "stdout" => JSON.generate([{ "data" => nil }]) } => "gh api graphql: no issue",
      { "stdout" => JSON.generate([{ "data" => { "repository" => { "issue" => { "id" => "I_12" } } } }]) } => "gh api graphql: no issue",
      { "stdout" => "<html>" } => "gh: not JSON: <html>" }.each do |said, why|
      status, result, = poll_trust(comments, routes: [{ "argv" => %w[api graphql], **said }, thumb, issue])
      assert_equal [0, { "signals" => [], "errors" => { KEY => "example/inbox#12: #{why}" } }], [status, result]
    end
  end

  def test_a_trust_request_is_closed_as_a_question_is
    text = "Approved via github (octocat). Started run r-3f2a."
    %w[trusted approved declined outdated edited expired gone].each do |kind|
      request = close_request.merge("protocol" => 2, "outcome" => { "kind" => kind, "text" => text })
      status, result, _, calls = run_adapter(request, fresh_routes)
      assert_equal [0, {}, ["#{text}\n\n<!-- wf:closed -->"]], [status, result, posted(calls)]
    end
  end

  def test_a_question_is_forwarded_as_before
    _, result, _, calls = run_adapter(forward_request(text: "See:\n```\n<b>x", options: OPTIONS), fresh_routes)
    assert_equal({ "ref" => "example/inbox#12", "url" => URL }, result)
    assert_equal ["See:\n```\n<b>x\n\nrun r-3f2a · acme/storefront · build · dev\n\n#{HOW}\n\n<!-- wf:key #{KEY} -->",
                  "1. Spaces — matches the rest of the repo\n\n<!-- wf:option 1 -->", "2. Tabs\n\n<!-- wf:option 2 -->"], posted(calls)
    _, result, = run_adapter(forward_request.merge("protocol" => 3), [])
    assert_equal "unknown protocol 3 (this adapter speaks 1, 2)", result["error"]
  end
  HOW = "👍 the option you pick. To add a note, comment first, then 👍 the option. " \
        "To answer in your own words, comment and 👍 your own comment."

  # As under systemd without LANG: text in and out is UTF-8 all the same.
  C_LOCALE = { "LC_ALL" => "C", "LANG" => nil }.freeze

  def test_every_verb_speaks_utf_8_without_a_utf_8_locale
    text = "Größe — 👍 or 日本?"
    options = [{ "label" => "Ja 👍", "description" => "größer" }]
    status, result, err, calls = run_adapter(forward_request(text: text, options: options), fresh_routes, locale: C_LOCALE)
    assert_equal [0, "", { "ref" => "example/inbox#12", "url" => URL }], [status, err, result]
    assert_equal text, flag(created(calls), "--title")
    assert_includes flag(created(calls), "--body-file"), text
    assert_equal ["1. Ja 👍 — größer\n\n<!-- wf:option 1 -->"], calls_of(calls, "issue", "comment").map { |c| flag(c, "--body-file") }

    found = [{ "number" => 12, "url" => URL, "author" => { "login" => "octocat" }, "body" => "#{text}\n\n<!-- wf:key #{KEY} -->" }]
    posted = [[{ "id" => 2001, "user" => OCTOCAT, "body" => "1. Ja 👍 — größer\n\n<!-- wf:option 1 -->" }]]
    routes = [{ "argv" => %w[issue list], "stdout" => JSON.generate(found) },
              { "argv" => ["api", COMMENTS_PATH], "stdout" => JSON.generate(posted) }]
    status, result, _, calls = run_adapter(forward_request(text: text, options: options), routes, locale: C_LOCALE)
    assert_equal [0, "example/inbox#12", 3], [status, result["ref"], calls.size]

    comments = [[gh_comment(2003, "schön 👍", "2026-12-10T11:02:30Z")]]
    status, result, = run_adapter(poll_request, [{ "argv" => ["api", COMMENTS_PATH], "stdout" => JSON.generate(comments) }],
                                  locale: C_LOCALE)
    assert_equal [0, ["schön 👍"]], [status, result["signals"].map { |s| s["text"] }]

    close = close_request.merge("outcome" => { "kind" => "answered_remote", "text" => "Answered: 👍 größer." })
    status, result, _, calls = run_adapter(close, fresh_routes, locale: C_LOCALE)
    assert_equal [0, {}], [status, result]
    assert_equal "Answered: 👍 größer.\n\n<!-- wf:closed -->", flag(calls.first, "--body-file")
  end

  def test_gh_failing_in_utf_8_is_the_error_without_a_utf_8_locale
    status, result, err, = run_adapter(forward_request, [{ "argv" => [], "stderr" => "✗ größer\n", "exit" => 1 }], locale: C_LOCALE)
    assert_equal [1, { "error" => "gh: exit 1: ✗ größer" }, "gh: exit 1: ✗ größer\n"], [status, result, err]
  end
end
