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
# comments come back as signals), then closes it. It leaves a closed issue and
# the wf labels in that repository.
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

  def call(verb, **fields)
    request = { "protocol" => 1, "verb" => verb,
                "hook" => { "name" => "github", "settings" => { "repos" => { PROJECT => @repo } } } }.merge(fields)
    out, err, st = Open3.capture3(ADAPTER, stdin_data: JSON.generate(request))
    result = JSON.parse(out)
    assert st.success?, "#{verb} failed: #{result} #{err}"
    refute result.key?("error"), "#{verb}: #{result["error"]}"
    result
  end

  def gh_json(*argv) = JSON.parse(Open3.capture2("gh", *argv).first)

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
      found = Open3.capture2("gh", "issue", "list", "--repo", @repo, "--label", "wf", "--state", "all",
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
