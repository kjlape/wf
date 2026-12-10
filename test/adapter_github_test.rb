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
     { "argv" => %w[issue close], "stdout" => "" }]
  end

  # Runs the adapter once with the stub: [status, result (parsed), stderr, gh calls].
  def run_adapter(request, routes)
    with_tmp do |dir|
      bin = File.join(dir, "bin")
      Dir.mkdir(bin)
      File.symlink(STUB, File.join(bin, "gh"))
      File.write(File.join(dir, "routes.json"), JSON.generate(routes))
      env = { "PATH" => "#{bin}:#{ENV.fetch("PATH")}", "GH_STUB_LOG" => File.join(dir, "gh.log"),
              "GH_STUB_ROUTES" => File.join(dir, "routes.json") }
      out, err, st = Open3.capture3(env, ADAPTER, stdin_data: JSON.generate(request))
      calls = File.exist?(env["GH_STUB_LOG"]) ? File.readlines(env["GH_STUB_LOG"]).map { |l| JSON.parse(l) } : []
      [st.exitstatus, JSON.parse(out), err, calls]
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
    body = flag(create, "--body")
    assert_includes body, "Tabs or spaces for the config file?"
    assert_includes body, "run r-3f2a · acme/storefront · build · dev"
    assert_includes body, "👍 the option you pick. To add a note, comment first, then 👍 the option. " \
                          "To answer in your own words, comment and 👍 your own comment."
    assert_includes body, "<!-- wf:key #{KEY} -->"

    comments = calls_of(calls, "issue", "comment")
    assert_equal [%w[12 example/inbox]] * 2, comments.map { |c| [c[2], flag(c, "--repo")] }
    assert_equal ["1. Spaces — matches the rest of the repo\n\n<!-- wf:option 1 -->",
                  "2. Tabs\n\n<!-- wf:option 2 -->"], comments.map { |c| flag(c, "--body") }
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
    assert_equal "number,url,body", flag(list, "--json")
  end

  def test_an_issue_already_carrying_the_keys_marker_is_returned_and_nothing_is_created
    found = [{ "number" => 7, "url" => "https://github.com/example/inbox/issues/7",
               "body" => "Other?\n\n<!-- wf:key r-3f2a:99@acme/storefront -->" },
             { "number" => 12, "url" => URL, "body" => "Tabs?\n\n<!-- wf:key #{KEY} -->" }]
    routes = [{ "argv" => %w[issue list], "stdout" => JSON.generate(found) }]
    status, result, err, calls = run_adapter(forward_request, routes)
    assert_equal [0, ""], [status, err]
    assert_equal({ "ref" => "example/inbox#12", "url" => URL }, result)
    assert_equal [%w[issue list]], calls.map { |c| c.first(2) }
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

  def test_a_question_without_options_posts_no_option_comments
    status, result, _, calls = run_adapter(forward_request(options: []), fresh_routes)
    assert_equal [0, { "ref" => "example/inbox#12", "url" => URL }], [status, result]
    assert_empty calls_of(calls, "issue", "comment")
    body = flag(created(calls), "--body")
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
    assert_includes flag(create, "--body"), text.strip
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

  def test_close_comments_with_the_outcome_and_its_marker_then_closes
    status, result, err, calls = run_adapter(close_request, fresh_routes)
    assert_equal [0, {}, ""], [status, result, err]
    assert_equal [%w[issue comment], %w[issue close]], calls.map { |c| c.first(2) }
    comment, close = calls
    assert_equal ["12", "example/inbox"], [comment[2], flag(comment, "--repo")]
    assert_equal "Answered via github (octocat): picked Spaces.\n\n<!-- wf:closed -->", flag(comment, "--body")
    assert_equal ["12", "example/inbox"], [close[2], flag(close, "--repo")]
  end

  def test_closing_an_issue_already_closed_is_fine
    routes = fresh_routes.map do |r|
      r["argv"] == %w[issue close] ? r.merge("stderr" => "! Issue example/inbox#12 (Tabs?) is already closed\n") : r
    end
    status, result, = run_adapter(close_request, routes)
    assert_equal [0, {}], [status, result]
  end

  def test_a_ref_that_is_not_repo_hash_number_is_an_error
    status, result, _, calls = run_adapter(close_request(ref: "example/inbox"), fresh_routes)
    assert_equal [1, { "error" => %(not a GitHub issue ref: "example/inbox" (want owner/repo#number)) }],
                 [status, result]
    assert_empty calls
  end
end
