# frozen_string_literal: true

require "test_helper"
require "open3"
require "json"
require "time"

# Opt-in, against the real GitHub (inbox hooks 06): run with
#   WF_SMOKE_GITHUB_REPO=<you>/<throwaway-repo> rake smoke:hooks
# Skips unless WF_SMOKE_GITHUB_REPO is set and `gh auth status` succeeds. It
# forwards a question with two options through the real adapter and gh,
# checks the issue, its labels, its marker and its option comments, forwards
# it again (the same issue comes back), polls it (inbox hooks 07: its option
# comments come back as signals), then closes it. A step with awkward code goes
# the same way, and is checked as GitHub shows it. It leaves two closed issues
# and the wf labels in that repository.
#
# With WF_SMOKE_WAIT=<seconds> it also prints the issue's URL and waits up to
# that long for a person to 👍 an option comment there, then checks that poll
# reports the 👍 with who gave it and when. The default, 0, skips the wait.
class AdapterGithubSmokeTest < Minitest::Test
  ADAPTER = File.expand_path("../adapters/github-issues/wf-hook-github", __dir__)
  PROJECT = "example/smoke"

  def setup
    @repo = ENV.fetch("WF_SMOKE_GITHUB_REPO", "")
    skip "WF_SMOKE_GITHUB_REPO is not set (name a throwaway repository)" if @repo.empty?
    _, _, st = Open3.capture3("gh", "auth", "status")
    skip "gh is not authenticated" unless st.success?
  rescue Errno::ENOENT
    skip "gh is not installed"
  end

  def call(verb, protocol: 1, **fields)
    request = { "protocol" => protocol, "verb" => verb,
                "hook" => { "name" => "github", "settings" => { "repos" => { PROJECT => @repo } } } }.merge(fields)
    out, err, st = capture(ADAPTER, stdin_data: JSON.generate(request))
    result = JSON.parse(out)
    assert st.success?, "#{verb} failed: #{result} #{err}"
    refute result.key?("error"), "#{verb}: #{result["error"]}"
    result
  end

  # What a command printed is UTF-8, whatever the locale.
  def capture(*argv, **opts)
    *texts, st = Open3.capture3(*argv, **opts)
    [*texts.map { |t| t.force_encoding("UTF-8") }, st]
  end

  def gh_json(*argv) = JSON.parse(capture("gh", *argv).first)

  def test_a_question_opens_an_issue_and_closes
    key = "smoke-#{Time.now.utc.strftime("%Y%m%d%H%M%S")}:1@#{PROJECT}"
    question = { "key" => key, "project" => PROJECT, "run" => key[/\A[^:]+/], "seq" => 1, "workflow" => "fix",
                 "step" => "build", "role" => "dev", "text" => "wf smoke test: tabs or spaces?",
                 "options" => [{ "label" => "Spaces", "description" => "matches the rest of the repo" },
                               { "label" => "Tabs", "description" => nil }],
                 "asked_at" => Time.now.utc.iso8601 }
    forwarded = call("forward", "question" => question)
    number = forwarded["ref"][/#(\d+)\z/, 1]
    assert_equal "#{@repo}##{number}", forwarded["ref"]
    puts "\n  opened #{forwarded["url"]}"

    issue = gh_json("issue", "view", number, "--repo", @repo, "--json", "title,body,labels,comments,url")
    assert_equal forwarded["url"], issue["url"]
    assert_equal "wf smoke test: tabs or spaces?", issue["title"]
    assert_includes issue["body"], "<!-- wf:key #{key} -->"
    assert_equal ["wf", "wf:#{PROJECT}"], issue["labels"].map { |l| l["name"] }.sort
    bodies = issue["comments"].map { |c| c["body"] }
    assert_equal 2, bodies.size
    assert_includes bodies[0], "<!-- wf:option 1 -->"
    assert_includes bodies[1], "<!-- wf:option 2 -->"

    # GitHub's search index can lag a new issue by some seconds.
    again = nil
    6.times do
      sleep 5
      found = capture("gh", "issue", "list", "--repo", @repo, "--label", "wf", "--state", "all",
                             "--search", %("wf:key #{key}" in:body), "--json", "number").first
      next if JSON.parse(found).empty?

      again = call("forward", "question" => question)
      break
    end
    assert_equal forwarded, again, "a second forward of the same key did not find the issue"

    item = { "key" => key, "ref" => forwarded["ref"] }
    comments = call("poll", "items" => [item])["signals"].select { |s| s["kind"] == "comment" }
    assert_equal [1, 2], comments.map { |c| c["option"] }
    comments.each do |c|
      assert_equal key, c["key"]
      assert_match(/\A\d+\z/, c["id"])
      assert_match(/\A#{Regexp.escape(forwarded["url"])}#issuecomment-#{c["id"]}\z/, c["url"])
      refute_empty c["author"]
      Time.iso8601(c["at"])
    end
    wait_for_a_thumbs_up(item, forwarded["url"], comments.map { |c| c["id"] })

    assert_equal({}, call("close", "item" => { "key" => key, "ref" => forwarded["ref"] },
                                   "outcome" => { "kind" => "run_ended", "text" => "wf smoke test done." }))
    closed = gh_json("issue", "view", number, "--repo", @repo, "--json", "state,comments")
    assert_equal "CLOSED", closed["state"]
    assert_includes closed["comments"].last["body"], "<!-- wf:closed -->"
  end

  # What a literal may not do, each on a line of its own; then enough lines for a second post.
  AWKWARD = "```\n@octocat <!-- hidden --> #1 https://example.com\n````ruby\n~~~\n<details><!--\n\n\n\ttab & &lt;\n" \
            "    ```\n</code></pre>\n- *not bold*\n\n<!-- wf:option 1 -->\n"

  def test_a_step_is_shown_whole_with_its_code_as_code
    require "cgi"
    key = "smoke-#{Time.now.utc.strftime("%Y%m%d%H%M%S")}:2@#{PROJECT}"
    literal = AWKWARD + (1..1000).map { |n| "line #{n} #{"x" * 70}\n" }.join
    item = { "kind" => "step", "key" => key, "project" => PROJECT, "title" => "wf smoke test: ship it?",
             "body" => [{ "text" => "Ship it? <!-- shown -->\n\n```ruby\nputs :unclosed" }, { "literal" => literal }, { "text" => "The end." }],
             "choices" => [{ "label" => "approve" }, { "label" => "reject" }] }
    forwarded = call("forward", protocol: 2, "item" => item)
    number = forwarded["ref"][/#(\d+)\z/, 1]
    polled = { "key" => key, "ref" => forwarded["ref"], "kind" => "step" }
    puts "\n  opened #{forwarded["url"]}"

    html = ["-H", "Accept: application/vnd.github.html+json"]
    issue = gh_json("api", "repos/#{@repo}/issues/#{number}", *html)
    comments = gh_json("api", "repos/#{@repo}/issues/#{number}/comments", *html)
    assert_equal 3, comments.size, "a second part, and the two exits"
    shown = [issue, comments.first].map { |post| post["body_html"] }
    code = shown.flat_map { |h| h.scan(%r{<pre[^>]*>(.*?)</pre>}m).flatten }.map { |h| CGI.unescapeHTML(h.gsub(/<[^>]*>/, "")).sub(/\n?\z/, "\n") }
    assert_equal "puts :unclosed\n", code.shift
    assert_equal literal, code.join, "every line of the code, as it is"
    assert_includes shown.first, "&lt;!-- shown --&gt;"
    assert_includes shown.last, "Part 2 of 2"
    refute_match(/<details|user-mention|issue-link|href=/, shown.join)

    signals = call("poll", protocol: 2, "items" => [polled])["signals"]
    assert_equal [1, 2], signals.map { |s| s["option"] }, "its exits alone"
  ensure
    call("close", "item" => polled, "outcome" => { "kind" => "run_ended", "text" => "wf smoke test done." }) if polled
  end

  def wait_for_a_thumbs_up(item, url, option_ids)
    wait = ENV.fetch("WF_SMOKE_WAIT", "0").to_i
    return if wait <= 0

    puts "\n  👍 an option comment on #{url} within #{wait}s"
    deadline = Time.now + wait
    thumbs = []
    while thumbs.empty? && Time.now < deadline
      sleep 5
      thumbs = call("poll", "items" => [item])["signals"].select { |s| s["kind"] == "thumbs_up" }
    end
    refute_empty thumbs, "no 👍 reported within #{wait}s"
    thumb = thumbs.first
    assert_includes option_ids, thumb["comment_id"]
    refute_empty thumb["by"]
    Time.iso8601(thumb["at"])
  end
end
