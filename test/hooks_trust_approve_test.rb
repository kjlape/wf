# frozen_string_literal: true

require "test_helper"
require "support/trust_requests"

# Trust and step hooks 14: a 👍 on a trust request's "React here" trusts the
# code it shows, and starts every run that waits for that (Hooks::Kinds::Trust,
# with the adapter and the daemon's end of its socket stood in for).
class HooksTrustApproveTest < Minitest::Test
  include TrustRequests

  # -- approving --

  def test_a_thumbs_up_trusts_the_code_shown_and_starts_the_run
    asked
    said(up)
    assert_equal [["acme/storefront", "Approved via github (octocat). Started run r-add-a-button."]], one_pass
    assert trusted?
    start, = starts = @daemon.starts
    assert_equal 1, starts.size
    # In the daemon's environment, whatever was asked with.
    assert_equal({ "op" => "start_waiting", "waiting" => "#{request["id"]}/w-1", "root" => File.join(@tmp, "roots/acme/storefront"), "dir" => File.join(@tmp, "storefront"),
                   "workflow" => "fix", "request" => "add a button", "inputs" => {}, "env" => {}, "digest" => @code.digest }, start)
    assert_equal({ "answered" => 1, "closed" => 1, "held" => 0, "forwarded" => 0 }, @pass.counts)

    assert_empty one_pass
    assert_empty @daemon.starts
  end

  def test_the_trust_record_says_where_it_came_from
    asked
    said(up(by: "OctoCat"))
    one_pass
    assert_equal "trusted 2026-12-11T09:00:00Z via github (OctoCat) https://example.invalid/1\n",
                 File.read(File.join(trust.dir, @code.digest))
  end

  def test_every_waiting_run_starts_one_added_after_the_thumbs_up_included
    asked
    refused("rename the menu")
    one_pass
    said(up)
    refused("drop the API")
    assert_equal [["acme/storefront", <<~TEXT.chomp]], one_pass
      Approved via github (octocat). Started 3 of 3 runs.

      - r-add-a-button: fix, "add a button"
      - r-rename-the-menu: fix, "rename the menu"
      - r-drop-the-API: fix, "drop the API"
    TEXT
    assert_equal ["add a button", "rename the menu", "drop the API"], @daemon.starts.map { |s| s["request"] }
  end

  def test_the_same_code_in_another_project_starts_too_and_its_item_says_so
    refused("add a page", project: "example/app", dir: checkout("app"))
    asked
    said(up)
    assert_equal [["acme/storefront", "Approved via github (octocat). Started run r-add-a-button."],
                  ["example/app", "Approved on another project's request. Started run r-add-a-page."]], one_pass.sort
    assert_equal 2, @daemon.starts.size
  end

  def test_another_hooks_item_says_it_was_approved_there
    asked
    one_pass(name: "fizzy")
    said(up)
    one_pass
    @signals = []
    assert_equal [["acme/storefront", "Approved via github. Started run r-add-a-button."]], one_pass(name: "fizzy")
  end

  def test_a_run_that_cannot_start_is_said_and_the_others_start
    asked
    refused("rename the menu")
    @daemon.answers["add a button"] = { "ok" => false, "error" => "wf: no workflow :fix" }
    said(up)
    assert_equal [["acme/storefront", <<~TEXT.chomp]], one_pass
      Approved via github (octocat). Started 1 of 2 runs.

      - not started: fix, "add a button": no workflow :fix
      - r-rename-the-menu: fix, "rename the menu"
    TEXT
  end

  # What's posted of why is wf's own words, never a path on the machine or
  # whatever a child wrote last; the machine's output has it all.
  def test_why_a_run_did_not_start_is_posted_in_wfs_words_alone
    asked
    @daemon.answers["add a button"] = { "ok" => false, "error" => "wf: run r-1 did not start within 30 s and was stopped; see /srv/x/r-1.log" }
    said(up)
    assert_equal [["acme/storefront", "Approved via github (octocat), but the run didn't start: it did not start in time"]], one_pass
    assert_equal 'answered 1, closed 1; not started (acme/storefront, fix "add a button"): ' \
                 "run r-1 did not start within 30 s and was stopped; see /srv/x/r-1.log", @pass.did
  end

  def test_what_is_posted_of_why_a_run_did_not_start
    posted = Wf::Hooks::Kinds::Trust.method(:posted)
    { "wf stopped while it was starting" => "wf stopped while it was starting",
      "/home/someone/src/app is gone" => "its directory is gone",
      "no workflow for acme/storefront" => "no workflow for its project",
      "no workflow :fxi in workflow.rb (declared: fix, ship)" => "no workflow :fxi",
      "no workflow :fxi" => "no workflow :fxi",
      "workflow :fix needs --input pr=<value> --input base=<value>" => "workflow :fix needs --input pr --input base",
      "workflow.rb changed before this run started" => "its workflow has changed since",
      "workflow.rb is not trusted (sha256 #{"a" * 64}). Review it" => "its workflow has changed since",
      "run r-1 did not start within 30 s and was stopped; see /x/log" => "it did not start in time",
      "the daemon did not answer within 60 s" => "the daemon did not answer",
      "the daemon did not answer (Broken pipe)" => "the daemon did not answer",
      "the daemon closed the connection without an answer" => "the daemon did not answer",
      "workflow.rb:1: require_relative \"nowhere\": cannot load /home/someone/nowhere.rb" => "its reason stays on the machine, in wf's output",
      "no workflow :a/b" => "its reason stays on the machine, in wf's output",
      "token=s3cret: Permission denied" => "its reason stays on the machine, in wf's output" }.each do |why, said|
      assert_equal said, posted.(why), why
    end
  end

  def test_one_run_that_cannot_start_is_said
    asked
    @daemon.answers["add a button"] = { "ok" => false, "error" => "wf: no workflow :fix" }
    said(up)
    assert_equal [["acme/storefront", "Approved via github (octocat), but the run didn't start: no workflow :fix"]], one_pass
  end

  # A run's checkout may be at other code than another's.
  def test_a_run_at_newer_code_is_not_started
    asked
    refused("rename the menu", dir: checkout("another"))
    checkout("another", OTHER)
    said(up)
    one_pass
    assert_equal ["add a button"], @daemon.starts.map { |s| s["request"] }
    assert_equal({ "add a button" => "started", "rename the menu" => "waiting" }, states)
    refute trusted?(Wf::Bundle.new("workflow.rb" => OTHER))
  end

  # -- what doesn't count --

  def test_a_thumbs_up_that_does_not_count_trusts_nothing
    asked
    said(up(by: "mallory"), up(on: "c"))
    assert_empty one_pass
    assert_nothing
    noted = [["mallory", "not on the whitelist"], ["octocat", %(only a 👍 or 👎 on "React here" counts)]]
    assert_equal noted, state.ignored.map { |i| i.values_at("author", "why") }
    one_pass
    assert_equal 2, state.ignored.size
  end

  def test_it_does_not_count_where_the_hook_no_longer_sends_trust_requests
    asked
    said(up)
    assert_empty one_pass(sends: %w[questions steps])
    assert_nothing
  end

  def test_it_does_not_count_once_its_giver_is_off_the_whitelist
    asked
    daemon_down
    said(up)
    one_pass
    @daemon = Daemon.new(@env)
    assert_empty one_pass(whitelist: %w[hubot])
    assert_nothing
  end

  def test_it_does_not_count_once_the_request_has_expired
    asked
    said(up)
    minutes(8 * 24 * 60)
    assert_equal [["acme/storefront", "Expired after 7 days. Nothing was trusted or started."]], one_pass
    assert_nothing("expired")
  end

  # It's closed by wf, whose state was put back to what it was before.
  def test_it_does_not_count_on_an_item_that_is_closed_on_the_service
    asked
    said(up(by: "mallory"), up)
    @answers["poll"] = { signals: @signals, posts: { key => @posts[key] }, closed: [key] }
    2.times { assert_empty one_pass }
    assert_nothing
    assert_equal [["mallory", "not on the whitelist"], ["octocat", "its item is closed"]], state.ignored.map { |i| i.values_at("author", "why") }
    said(down)
    @answers["poll"] = { signals: @signals, closed: [key] }
    assert_empty one_pass
    assert_nothing
    # Somebody opens it again.
    @answers.clear
    assert_equal 1, one_pass.size
    assert_nothing("declined")
  end

  def test_one_held_is_dropped_as_the_item_is_closed_on_the_service
    asked
    daemon_down
    said(up)
    one_pass
    @daemon = Daemon.new(@env)
    @answers["poll"] = { signals: @signals, posts: { key => @posts[key] }, closed: [key] }
    one_pass
    assert_nothing
    assert_nil item["pending"]
  end

  def test_it_does_not_count_once_no_run_waits
    asked
    waiting.withdraw(dir: checkout("storefront"), workflow: "fix", request: "add a button", inputs: {}, digest: @code.digest)
    said(up)
    one_pass
    assert_nothing("withdrawn")
  end

  # -- code that isn't what was shown --

  def test_a_file_changed_between_the_check_and_the_start_does_not_run
    asked
    said(up)
    changed = kinds(before: -> { checkout("storefront", OTHER) })
    assert_equal [["acme/storefront", "Approved via github (octocat), but the run didn't start: its workflow has changed since"]],
                 one_pass(kinds: changed)
    assert_empty @daemon.starts
    # What was shown is trusted, not what's there now.
    assert_equal [true, false], [trusted?, trusted?(Wf::Bundle.new("workflow.rb" => OTHER))]
  end

  def test_kept_bytes_that_no_longer_hash_to_their_digest_stop_it
    asked
    File.binwrite(File.join(Wf::Waiting.dir(@env), "code", @code.digest), OTHER)
    said(up)
    assert_empty one_pass
    assert_nothing
  end

  # -- wf's own posts --

  # The service still reports reactions to a "React here" that was hidden.
  def test_a_react_comment_missing_from_the_posts_stops_it
    asked
    said(up)
    @posts[key].delete("react")
    assert_equal [true], one_pass.map { |_, text| text.start_with?("Edited: ") }
    assert_nothing
  end

  # An add names its own posts only, of which there may be several.
  def test_every_part_of_an_added_run_is_checked_beside_the_rest
    asked
    added = { "added w-2" => "f-added", "added w-2 part 2" => "f-more" }
    @answers["add"] = { posts: added, parts: 2 }
    refused("rename the menu")
    one_pass
    assert_equal POSTS.merge(added), item["posts"]
    said(up)
    @posts[key] = { **POSTS, **added, "added w-2 part 2" => "f-edited" }
    assert_equal [true], one_pass.map { |_, text| text.start_with?("Edited: ") }
    assert_nothing
  end

  # Somebody's, or one whose result was lost: nobody can tell what it said.
  def test_a_post_wf_does_not_know_of_stops_it
    asked
    said(up)
    ["added w-9", "added w-9 part 2", "part 2"].each do |post|
      @posts[key][post] = "f"
      assert_empty one_pass
      assert_nothing
      @posts[key].delete(post)
    end
  end

  def test_an_added_runs_post_whose_result_was_lost_is_known_by_the_next_pass
    asked
    refused("rename the menu")
    @posts[key]["added w-2"] = "f-added"
    said(up)
    @answers["add"] = Wf::Hooks::TimedOut.new("no result in 60s")
    assert_raises(Wf::Hooks::TimedOut) { one_pass }
    assert_nothing
    @answers.clear
    assert_equal 1, one_pass.size
    assert_equal({ "add a button" => "started", "rename the menu" => "started" }, states)
  end

  # And then its run was typed by hand, say, so it's never added again.
  def test_nor_does_the_post_of_a_run_that_no_longer_waits_stop_it
    asked
    refused("rename the menu")
    @posts[key]["added w-2"] = "f-added"
    @answers["add"] = Wf::Hooks::TimedOut.new("no result in 60s")
    assert_raises(Wf::Hooks::TimedOut) { one_pass }
    waiting.change { |requests| requests[0]["runs"][1]["state"] = "withdrawn" }
    said(up)
    assert_equal 1, one_pass.size
    assert trusted?
  end

  # -- a run the item doesn't show --

  def test_it_waits_for_a_run_that_could_not_be_added
    asked
    refused("rename the menu")
    refused("drop the API")
    said(up)
    [Wf::Hooks::Failed.new("exit 1"), Wf::Hooks::Refused.new("says something else"), { too_long: true }].each do |reply|
      @answers["add"] = reply
      assert_raises(Wf::Hooks::Failed) { one_pass }
      assert_nothing
      assert_nothing("waiting", "rename the menu")
      assert_nil request["approved"]
      assert_equal "octocat", item["pending"]["via"]["author"]
    end
    @answers.clear
    assert_equal ["Approved via github (octocat). Started 3 of 3 runs."], one_pass.map { |_, text| text.lines[0].chomp }
  end

  def test_the_owner_can_trust_it_in_wf_meanwhile
    asked
    refused("rename the menu")
    said(up)
    @answers["add"] = { too_long: true }
    assert_raises(Wf::Hooks::Failed) { one_pass }
    trust.trust!(@code.digest)
    Wf::Waiting::Start.new(@env, clock: @clock).call(@code.digest)
    assert_equal ["Trusted in wf. Started 2 of 2 runs."], one_pass.map { |_, text| text.lines[0].chomp }
  end

  def test_a_run_that_could_not_be_added_holds_up_no_decline
    asked
    refused("rename the menu")
    said(down)
    @answers["add"] = Wf::Hooks::Failed.new("exit 1")
    assert_raises(Wf::Hooks::Failed) { one_pass }
    assert_nothing("declined")
    assert_nothing("declined", "rename the menu")
  end

  def test_nor_does_one_that_no_longer_waits
    asked
    refused("rename the menu")
    said(up)
    @answers["add"] = Wf::Hooks::Failed.new("exit 1")
    withdraw = lambda do
      waiting.change { |requests| requests[0]["runs"][1]["state"] = "withdrawn" }
      { signals: @signals, posts: @posts }
    end
    define_singleton_method(:answer) { |verb, body| verb == "poll" ? withdraw.call : super(verb, body) }
    assert_raises(Wf::Hooks::Failed) { one_pass }
    assert trusted?
  end

  # One may be refused between the 👍 and the pass that reads it, or as it does.
  def test_a_run_refused_once_the_pass_has_added_the_others_starts_too
    asked
    said(up)
    define_singleton_method(:answer) do |verb, body|
      refused("rename the menu") if verb == "poll"
      super(verb, body)
    end
    assert_equal 1, one_pass.size
    assert_equal({ "add a button" => "started", "rename the menu" => "started" }, states)
  end

  def test_a_react_comment_of_another_accounts_is_a_comment
    asked
    said(up(on: "forged"))
    @signals << @signals[0].merge("id" => "forged", "author" => "mallory", "react" => false)
    assert_empty one_pass
    assert_nothing
  end

  def test_posts_that_could_not_be_read_stop_it_for_this_pass
    asked
    said(up)
    [{}, { posts: nil }, { posts: {} }, { posts: { key => nil } }, { posts: { key => "f-item" } }].each do |read|
      @answers["poll"] = { signals: @signals, **read }
      assert_empty one_pass
      assert_nothing
    end
    @answers["poll"] = { signals: @signals, posts: { key => @posts[key] }, errors: { key => "HTTP 502" } }
    assert_raises(Wf::Hooks::Failed) { one_pass }
    assert_nothing

    @answers.clear
    assert_equal 1, one_pass.size
    assert trusted?
  end

  # There's nothing to tell by whether they were edited.
  def test_an_item_whose_posts_the_adapter_did_not_give_can_never_be_approved
    refused("add a button")
    [{}, { posts: {} }, { posts: { "item" => "f-item" } }, { posts: { "item" => nil, "react" => nil } }].each do |given|
      @answers["forward"] = { ref: "ref", url: "u", **given }
      one_pass
      said(up)
      @posts[key] = given.fetch(:posts, {})
      assert_empty one_pass
      assert_nothing
      FileUtils.rm_rf(Wf::Hooks::State.dir(@env))
    end
  end

  # An adapter names each post it took, so a part it leaves out can't be edited unseen.
  def test_an_item_whose_parts_the_adapter_did_not_all_give_can_never_be_approved
    refused("add a button")
    parted = { **POSTS, "part 2" => "f-part" }
    [{ posts: POSTS }, { posts: POSTS, parts: 2 }, { posts: parted, parts: 3 }, { posts: POSTS, parts: "1" }, { posts: POSTS, parts: 0 }].each do |given|
      @answers["forward"] = { ref: "ref", url: "u", **given }
      one_pass
      said(up)
      @posts[key] = given[:posts].dup
      assert_empty one_pass, given
      assert_nothing
      FileUtils.rm_rf(Wf::Hooks::State.dir(@env))
      @signals.clear
    end
    @answers["forward"] = { ref: "ref", url: "u", posts: parted, parts: 2 }
    one_pass
    said(up)
    @posts[key] = parted.dup
    assert_equal 1, one_pass.size
    assert trusted?
  end

  def test_nor_one_whose_added_runs_parts_it_did_not_all_give
    asked
    [{ posts: { "added w-2" => "x" } }, { posts: { "added w-2" => "x" }, parts: 2 }].each_with_index do |given, n|
      @answers["add"] = given
      refused("rename the menu #{n}")
      one_pass
      assert item["unchecked"], given
    end
  end

  def test_nor_one_with_an_added_run_whose_post_it_did_not_give
    asked
    @answers["add"] = { posts: { "added w-9" => "x" }, parts: 1 }
    refused("rename the menu")
    one_pass
    said(up)
    @posts[key]["added w-9"] = "x"
    assert_empty one_pass
    assert_nothing
    @answers.clear
    refused("drop the API")
    assert_empty one_pass
    assert_nothing
  end

  def test_an_item_too_long_can_never_be_approved
    refused("add a button")
    forward = ->(body) { body["item"]["react"] ? { too_long: true } : { ref: "ref", url: "u", posts: POSTS, parts: 1 } }
    define_singleton_method(:answer) { |verb, body| verb == "forward" ? forward.call(body) : super(verb, body) }
    one_pass
    said(up)
    @posts[key] = POSTS.dup
    assert_empty one_pass
    assert_nothing
    assert_empty state.ignored
  end

  # -- once --

  def test_two_hooks_thumbs_up_at_once_start_each_run_once
    words = %w[one two three]
    words.each { |w| refused(w) }
    one_pass
    one_pass(name: "fizzy")
    said(up)
    closed = %w[github fizzy].map { |name| Thread.new { one_pass(name: name) } }.flat_map(&:value)
    closed += one_pass + one_pass(name: "fizzy")
    assert_equal words, @daemon.starts.map { |s| s["request"] }.sort_by { |w| words.index(w) }
    assert_equal 2, closed.size
    assert(closed.all? { |_, text| text.start_with?("Approved via ") && text.include?("Started 3 of 3 runs.") })
  end

  def test_a_pass_killed_after_trusting_finishes_on_the_next
    asked
    said(up)
    assert_raises(Interrupt) { one_pass(kinds: kinds(after: -> { raise Interrupt })) }
    assert_equal [true, { "add a button" => "waiting" }], [trusted?, states]
    said # and the 👍 is taken back: it was trusted all the same
    assert_equal [["acme/storefront", "Approved via github (octocat). Started run r-add-a-button."]], one_pass
    assert_equal 1, @daemon.starts.size
  end

  def test_a_pass_killed_before_trusting_has_trusted_nothing
    asked
    said(up)
    assert_raises(Interrupt) { one_pass(kinds: kinds(before: -> { raise Interrupt })) }
    assert_nothing
    said
    assert_empty one_pass
    assert_nothing
    said(up)
    assert_equal 1, one_pass.size
    assert_equal 1, @daemon.starts.size
  end

  # One being started as the starter died isn't started again.
  def test_a_pass_killed_while_starting_starts_nothing_twice
    asked
    waiting.change { |requests| requests[0]["runs"][0]["state"] = "starting" }
    said(up)
    trust.trust!(@code.digest)
    one_pass
    assert_empty @daemon.starts
  end

  # The daemon goes down between the trust and the start.
  def test_runs_approved_as_the_daemon_stops_start_once_it_is_back
    asked
    said(up)
    assert_empty one_pass(kinds: kinds(after: -> { daemon_down }))
    assert_equal [true, { "add a button" => "waiting" }], [trusted?, states]
    assert_empty one_pass
    @daemon = Daemon.new(@env)
    assert_equal [["acme/storefront", "Approved via github (octocat). Started run r-add-a-button."]], one_pass
  end

  # -- held --

  def test_without_a_daemon_it_is_held_and_nothing_is_trusted
    asked
    daemon_down
    said(up)
    assert_empty one_pass
    assert_nothing
    assert_equal [1, "octocat"], [@pass.counts["held"], item["pending"]["via"]["author"]]
    @daemon = Daemon.new(@env)
    assert_equal 1, one_pass.size
    assert trusted?
    assert_nil item["pending"]
  end

  def test_one_that_is_stopping_is_none
    asked
    Wf::Daemon::StopFlag.new(@env).write!(why: "kernel update")
    said(up)
    one_pass
    assert_nothing
    assert item["pending"]
  end

  def test_a_held_one_stays_held_while_the_posts_cannot_be_read
    asked
    daemon_down
    said(up)
    one_pass
    @daemon = Daemon.new(@env)
    @answers["poll"] = { signals: @signals }
    assert_empty one_pass
    assert_nothing
    assert item["pending"]
  end

  def test_a_held_one_taken_back_trusts_nothing
    asked
    daemon_down
    said(up)
    one_pass
    @daemon = Daemon.new(@env)
    said
    assert_empty one_pass
    assert_nothing
    assert_nil item["pending"]
  end

  def test_a_held_one_is_dropped_with_its_item
    asked
    daemon_down
    said(up)
    one_pass
    @daemon = Daemon.new(@env)
    @answers["poll"] = { signals: [], gone: [key] }
    assert_empty one_pass
    assert_nothing
    assert_nil item["pending"]
    assert_equal ["held answer dropped: its item was deleted"], state.ignored.map { |i| i["why"] }.last(1)
  end

  def test_a_held_one_is_dropped_as_the_request_ends
    asked
    one_pass(name: "fizzy")
    daemon_down
    said(up)
    one_pass
    one_pass(name: "fizzy")
    @daemon = Daemon.new(@env)
    one_pass
    one_pass(name: "fizzy", sends: %w[questions])
    assert_equal "held answer dropped: the workflow was approved via github", state("fizzy").ignored.last["why"]
    assert_empty state.ignored

    refused("rename the menu", code: other = Wf::Bundle.new("workflow.rb" => OTHER), dir: checkout("storefront", OTHER))
    daemon_down
    one_pass
    request = waiting.requests.last
    said(up, key: "#{request["id"]}@#{request["project"]}")
    one_pass
    trust.trust!(other.digest)
    @daemon = Daemon.new(@env)
    Wf::Waiting::Start.new(@env, clock: @clock).call(other.digest)
    one_pass
    assert_equal "held answer dropped: the workflow was trusted in wf", state.ignored.last["why"]
  end

  # -- a file somebody spoiled --

  def test_a_request_marked_wrong_stops_no_pass
    asked
    said(up)
    waiting.change { |requests| requests[0]["approved"] = "x" }
    assert_empty one_pass
    refute trusted?
  end
end
