# frozen_string_literal: true

require "test_helper"
require "support/trust_requests"

# Trust and step hooks 15: a 👎 on a trust request's "React here" declines the
# runs that wait on it; and when what it shows is no longer true, it closes and
# they're asked about anew.
class HooksTrustDeclineTest < Minitest::Test
  include TrustRequests

  DECLINED = "Declined via github (octocat). Nothing was trusted or started."

  # A kind that does something just before or after its waiting store does.
  def kind_with(before: nil, after: nil, &block)
    method = before || after
    test = self
    kind = Class.new(Wf::Hooks::Kinds::Trust)
    kind.define_method(:waiting) do
      @watched ||= super().tap do |store|
        store.define_singleton_method(method) do |*args, **opts, &b|
          test.instance_exec(&block) if before
          super(*args, **opts, &b).tap { test.instance_exec(&block) if after }
        end
      end
    end
    [kind]
  end

  # -- declining --

  def test_a_thumbs_down_declines_every_run_waiting_on_the_request
    asked
    refused("rename the menu")
    one_pass
    said(down)
    refused("drop the API")
    assert_equal [["acme/storefront", DECLINED]], one_pass
    refute trusted?
    assert_equal({ "add a button" => "declined", "rename the menu" => "declined", "drop the API" => "declined" }, states)
    assert_equal({ "hook" => "github", "author" => "octocat", "url" => "https://example.invalid/1", "at" => "2026-12-11T09:00:00Z" },
                 request["declined"])
    assert_empty one_pass
    assert_empty @daemon.starts
  end

  def test_the_earlier_of_a_thumbs_up_and_a_thumbs_down_counts
    asked
    said(down(minute: 1), up(by: "hubot", minute: 2))
    assert_equal [["acme/storefront", DECLINED]], one_pass(whitelist: %w[octocat hubot])
    assert_nothing("declined")

    asked("rename the menu")
    id = waiting.requests.last["id"]
    said(up(by: "hubot", minute: 1), down(minute: 2), key: "#{id}@acme/storefront")
    assert_equal 1, one_pass(whitelist: %w[octocat hubot]).size
    assert_equal ["rename the menu"], @daemon.starts.map { |s| s["request"] }
  end

  def test_one_not_on_the_whitelist_or_elsewhere_declines_nothing
    asked
    said(down(by: "mallory"), down(on: "c"))
    assert_empty one_pass
    assert_nothing
  end

  def test_declined_runs_are_not_asked_about_again_and_never_start
    asked
    said(down)
    one_pass
    assert_equal :declined, refused("add a button")
    assert_empty one_pass
    assert_empty @sent
    trust.trust!(@code.digest)
    Wf::Waiting::Start.new(@env, clock: @clock).call(@code.digest)
    one_pass
    assert_empty @daemon.starts
    assert_equal({ "add a button" => "declined" }, states)
  end

  def test_another_run_of_declined_code_is_asked_about
    asked
    said(down)
    one_pass
    assert_equal :asked, refused("rename the menu")
    assert_empty one_pass
    assert_equal ["#{waiting.requests.last["id"]}@acme/storefront"], @sent.map { |i| i["key"] }
  end

  def test_declining_leaves_another_projects_request_open
    refused("add a page", project: "example/app", dir: checkout("app"))
    asked
    said(down)
    assert_equal [["acme/storefront", DECLINED]], one_pass
    assert_equal({ "add a page" => "waiting", "add a button" => "declined" }, states)
  end

  def test_a_decline_needs_no_daemon_and_no_post_check
    asked
    daemon_down
    @posts[key]["item"] = "f-edited"
    said(down)
    assert_equal [["acme/storefront", DECLINED]], one_pass
    assert_nothing("declined")
  end

  def test_nor_the_code_shown
    asked
    checkout("storefront", OTHER)
    said(down)
    assert_equal [["acme/storefront", DECLINED]], one_pass
  end

  def test_a_held_thumbs_up_whose_giver_then_declines_is_a_decline
    asked
    daemon_down
    said(up)
    one_pass
    said(up(minute: 1), down(minute: 2))
    assert_equal [["acme/storefront", DECLINED]], one_pass
    assert_nothing("declined")
  end

  def test_another_hooks_item_says_it_was_declined_there
    asked
    one_pass(name: "fizzy")
    daemon_down
    said(up(by: "hubot"))
    one_pass(name: "fizzy", whitelist: %w[hubot])
    said(up(by: "hubot"), down(minute: 2))
    one_pass
    assert_equal [["acme/storefront", "Declined via github. Nothing was trusted or started."]],
                 one_pass(name: "fizzy", whitelist: %w[hubot])
    assert_equal "held answer dropped: the request was declined via github", state("fizzy").ignored.last["why"]
  end

  def test_an_approval_cut_short_before_it_trusted_the_code_can_be_declined
    asked
    said(up)
    assert_raises(Interrupt) { one_pass(kinds: kinds(before: -> { raise Interrupt })) }
    said(down)
    assert_equal [["acme/storefront", DECLINED]], one_pass
    assert_nothing("declined")
  end

  # Another hook has read a 👍, and not trusted the code yet.
  def test_a_decline_before_an_approval_has_trusted_the_code_stops_it
    asked
    one_pass(name: "fizzy")
    said(up)
    kinds = kind_with(after: :approve!) do
      said(down)
      one_pass(name: "fizzy")
    end
    assert_equal [["acme/storefront", "Declined via fizzy. Nothing was trusted or started."]], one_pass(kinds: kinds)
    assert_nothing("declined")
  end

  def test_once_the_code_is_trusted_it_declines_nothing
    asked
    said(down)
    one_pass(kinds: kind_with(before: :decline!) { trust.trust!(@code.digest) })
    assert trusted?
    assert_equal({ "add a button" => "waiting" }, states)
    assert_equal 1, Wf::Waiting::Start.new(@env, clock: @clock).call(@code.digest).size
    assert_equal [["acme/storefront", "Trusted in wf. Started run r-add-a-button."]], one_pass
  end

  # It may go back to waiting: the next pass declines it then.
  def test_a_run_being_started_is_not_declined
    asked
    refused("rename the menu")
    set = ->(state) { waiting.change { |requests| requests[0]["runs"][0]["state"] = state } }
    set.("starting")
    said(down)
    assert_empty one_pass
    assert_equal({ "add a button" => "starting", "rename the menu" => "waiting" }, states)
    set.("waiting")
    assert_equal [["acme/storefront", DECLINED]], one_pass
    assert_equal [:declined, :declined], ["add a button", "rename the menu"].map { |words| refused(words) }
  end

  def test_a_request_declined_wrong_is_not_read
    asked
    waiting.change { |requests| requests[0]["declined"] = "x" }
    assert_empty waiting.requests
  end

  def test_a_thumbs_down_means_nothing_on_a_question_or_a_step
    said(down, key: "k")
    assert_nil Wf::Hooks::Answers.decide(@signals, whitelist: %w[octocat], options: 2)[:answer]
    hook = Wf::Hooks::Hook.new(name: "github", adapter: "x", whitelist: %w[octocat], settings: {}, sends: %w[questions steps])
    [Wf::Hooks::Kinds::Question, Wf::Hooks::Kinds::Step].each do |kind|
      target = Wf::Hooks::Kinds::Target.new(open: true, options: 2)
      decided = kind.new(hook, env: @env, clock: @clock, key: @key, state: state).decide(@signals, target, held: nil)
      assert_equal [nil, []], [decided[:answer], decided[:ignored].reject { |i| i[:author] == "wf-bot" }], kind.name
    end
  end

  # -- asked anew --

  NEWER = Wf::Bundle.new("workflow.rb" => OTHER)
  OUT_OF_DATE = "Out of date: the workflow changed after this was sent. Nothing was trusted or started. A new request follows."
  OVERTAKEN = "Out of date: the workflow changed after this was sent, to a version you already trust. " \
              "Nothing was started; run it again in wf."
  EDITED = "Edited: a post here was changed or deleted after wf sent it. Nothing was trusted or started. A new request follows."

  # Trusts code at a time by the test's clock.
  def trust_at(code, time = @clock.now)
    trust.trust!(code.digest)
    File.utime(time, time, File.join(trust.dir, code.digest))
  end

  # The requests each run waits on: its words => the digest.
  def waits
    waiting.requests.flat_map { |r| r["runs"].filter_map { |run| [run["request"], r["digest"]] if run["state"] == "waiting" } }.to_h
  end

  def test_a_thumbs_up_on_changed_code_closes_and_asks_again
    asked
    refused("rename the menu")
    one_pass
    checkout("storefront", OTHER)
    said(up)
    assert_equal [["acme/storefront", OUT_OF_DATE]], one_pass
    assert_empty @daemon.starts
    refute trusted? || trusted?(NEWER)
    assert_equal({ "add a button" => NEWER.digest, "rename the menu" => NEWER.digest }, waits)
    assert_equal 0, @pass.counts["answered"]

    minutes(6 * 24 * 60)
    assert_empty one_pass
    assert_equal 1, @sent.size
    assert_includes JSON.generate(@sent), "another version"
    # It has 7 days of its own.
    minutes(6 * 24 * 60)
    said(up, key: @sent[0]["key"])
    @posts[@sent[0]["key"]] = POSTS.dup
    assert_equal 1, one_pass.size
    assert_equal [[false, true], 2], [[trusted?, trusted?(NEWER)], @daemon.starts.size]
  end

  def test_changed_to_code_already_trusted_closes_and_starts_nothing
    trust_at(NEWER, @clock.now - 60)
    asked
    checkout("storefront", OTHER)
    said(up)
    assert_equal [["acme/storefront", OVERTAKEN]], one_pass
    assert_nothing("outdated")
    one_pass
    assert_equal [[], [], ["overtaken"]], [@sent, @daemon.starts, ended]
  end

  # One directory's newer code is trusted, another's isn't.
  def test_only_those_at_code_nobody_trusts_are_asked_about
    third = "#{HELLO}# a third\n"
    trust_at(NEWER, @clock.now - 60)
    refused("rename the menu", dir: checkout("another"))
    asked
    checkout("another", OTHER)
    checkout("storefront", third)
    said(up)
    assert_equal [["acme/storefront", OUT_OF_DATE]], one_pass
    assert_equal({ "add a button" => Wf::Bundle.new("workflow.rb" => third).digest }, waits)
    assert_empty @daemon.starts
  end

  def test_an_edited_post_closes_and_asks_again
    asked
    old = key
    said(up)
    @posts[old]["item"] = "f-edited"
    assert_equal [["acme/storefront", EDITED]], one_pass
    assert_nothing("waiting")
    one_pass
    new = "#{waiting.requests.last["id"]}@acme/storefront"
    assert_equal [new], @sent.map { |i| i["key"] }
    refute_equal old, new
    said(up, key: new)
    assert_equal [["acme/storefront", "Approved via github (octocat). Started run r-add-a-button."]], one_pass
  end

  def test_a_deleted_post_too
    asked
    said(up)
    @posts[key] = { "react" => "f-react" }
    assert_equal [["acme/storefront", EDITED]], one_pass
    assert_nothing
  end

  def test_an_added_runs_post_too
    asked
    refused("rename the menu")
    one_pass
    said(up)
    @posts[key].delete("added w-2")
    assert_equal [["acme/storefront", EDITED]], one_pass
    assert_nothing
    assert_nothing("waiting", "rename the menu")
    one_pass
    assert_equal 1, @sent.size
  end

  def test_an_edited_post_over_changed_code_asks_about_the_code_there_is
    asked
    said(up)
    @posts[key]["item"] = "f-edited"
    checkout("storefront", OTHER)
    assert_equal [["acme/storefront", EDITED]], one_pass
    assert_equal({ "add a button" => NEWER.digest }, waits)
  end

  # Nothing is asked anew, so it isn't said.
  def test_an_edited_post_over_code_already_trusted_says_that
    trust_at(NEWER, @clock.now - 60)
    asked
    said(up)
    @posts[key]["item"] = "f-edited"
    checkout("storefront", OTHER)
    assert_equal [["acme/storefront", OVERTAKEN]], one_pass
  end

  def test_an_edited_post_alone_closes_nothing
    asked
    @posts[key]["item"] = "f-edited"
    said
    assert_empty one_pass
    assert_nothing
  end

  # An adapter whose posts never read as it said, or somebody who goes on
  # editing them, and a login that 👍s whatever comes.
  def test_asking_again_and_again_stops
    asked
    define_singleton_method(:answer) do |verb, body|
      next super(verb, body) unless verb == "poll"

      signals = body["items"].flat_map do |i|
        said(up, key: i["key"])
        @signals
      end
      { signals: signals, posts: body["items"].to_h { |i| [i["key"], { "item" => "f-other", "react" => "f-react" }] } }
    end
    sent = []
    30.times { one_pass && sent.concat(@sent) }
    assert_equal 9, sent.size, "the first made ten"
    assert_nothing
    noted = state.ignored.last
    assert_equal ["octocat", "10 trust requests were sent for this project in the last day"], noted.values_at("author", "why")
    assert_equal 1, state.ignored.size
    # It can be declined still.
    singleton_class.remove_method(:answer)
    said(down, key: "#{waiting.requests.last["id"]}@acme/storefront")
    assert_equal [["acme/storefront", DECLINED]], one_pass
  end

  def test_a_refusal_at_newer_code_moves_the_waiting_runs
    asked
    old = key
    checkout("storefront", OTHER)
    refused("rename the menu", dir: File.join(@tmp, "storefront"), code: NEWER)
    said(up)
    assert_equal [["acme/storefront", OUT_OF_DATE]], one_pass
    assert_equal({ "add a button" => NEWER.digest, "rename the menu" => NEWER.digest }, waits)
    item, = @sent
    refute_equal old, item["key"]
    blocks = JSON.generate(item)
    assert_operator blocks.index("rename the menu"), :<, blocks.index("add a button"), "the one just typed is first"
    assert_empty @daemon.starts
  end

  def test_runs_in_checkouts_that_differ_split_between_starting_and_a_new_request
    asked
    refused("rename the menu", dir: checkout("another"))
    refused("add a page", project: "example/app", dir: checkout("app"))
    refused("drop a page", project: "example/app", dir: checkout("app too"))
    one_pass
    checkout("another", OTHER)
    checkout("app", OTHER)
    said(up)
    @posts[key]["added w-2"] = "f-added"
    assert_equal [["acme/storefront", <<~ONE.chomp], ["example/app", <<~TWO.chomp]], one_pass.sort
      Approved via github (octocat). Started 1 of 2 runs.

      - r-add-a-button: fix, "add a button"
      - waiting on a new request: fix, "rename the menu": its workflow has changed since
    ONE
      Approved on another project's request. Started 1 of 2 runs.

      - waiting on a new request: fix, "add a page": its workflow has changed since
      - r-drop-a-page: fix, "drop a page"
    TWO
    assert_equal({ "rename the menu" => NEWER.digest, "add a page" => NEWER.digest }, waits)
    refute trusted?(NEWER)
    one_pass
    assert_equal %w[acme/storefront example/app], @sent.map { |i| i["project"] }.sort
  end

  def test_another_projects_request_none_of_whose_runs_is_at_the_code
    refused("add a page", project: "example/app", dir: checkout("app"))
    asked
    checkout("app", OTHER)
    said(up)
    assert_includes one_pass, ["example/app", "Approved on another project's request, but the run didn't start: " \
                                              "its workflow has changed since"]
    assert_equal({ "add a page" => NEWER.digest }, waits)
  end

  def test_an_edit_alone_changes_nothing
    trust_at(NEWER, @clock.now - 60) # as when a branch with it is checked out
    asked
    checkout("storefront", OTHER)
    assert_empty one_pass
    said
    assert_empty one_pass
    assert_nothing
    assert_equal [nil], ended
  end

  def test_newer_code_trusted_in_wf_closes_it
    asked
    refused("rename the menu", dir: checkout("another"))
    one_pass
    checkout("storefront", OTHER)
    trust_at(NEWER)
    assert_empty one_pass, "another's run is at the code shown still"
    checkout("another", OTHER)
    assert_equal [["acme/storefront", OVERTAKEN]], one_pass
    assert_empty @daemon.starts
  end

  def test_a_second_hooks_item_closes_too
    asked
    one_pass(name: "fizzy")
    daemon_down
    said(up)
    one_pass(name: "fizzy")
    @daemon = Daemon.new(@env)
    checkout("storefront", OTHER)
    one_pass
    assert_equal [["acme/storefront", OUT_OF_DATE]], one_pass(name: "fizzy")
    assert_equal "held answer dropped: the workflow changed", state("fizzy").ignored.last["why"]

    one_pass
    key = @sent[0]["key"]
    said(up, key: key)
    @posts[key] = { "item" => "f-edited", "react" => "f-react" }
    2.times { assert_equal [["acme/storefront", EDITED]], one_pass(name: %w[github fizzy][_1]) }
  end

  # Nothing to ask about: it may come back.
  def test_code_that_cannot_be_read_leaves_it_open
    asked
    FileUtils.rm_f(File.join(@tmp, "storefront/workflow.rb"))
    said(up)
    assert_empty one_pass
    assert_nothing
    @posts[key]["item"] = "f-edited"
    assert_empty one_pass
    assert_nothing
  end

  def test_so_does_code_at_which_its_run_was_declined
    asked
    said(down)
    one_pass
    checkout("storefront", OTHER)
    refused("add a button", dir: File.join(@tmp, "storefront"), code: NEWER)
    one_pass
    checkout("storefront")
    said(up, key: "#{waiting.requests.last["id"]}@acme/storefront")
    assert_empty one_pass
    assert_equal ["declined", nil], ended
    assert_empty @daemon.starts
  end

  # Another hook trusts the code as this one finds its post edited.
  def test_once_the_code_is_trusted_nothing_is_asked_anew
    asked
    said(up)
    @posts[key]["item"] = "f-edited"
    one_pass(kinds: kind_with(before: :resend) { trust.trust!(@code.digest) })
    assert_equal [nil], ended
  end

  # As an owner's 👍 does of the workflow changed between its check and its start.
  def test_an_approval_whose_request_was_taken_from_under_it_trusts_nothing
    asked
    said(up)
    kinds = kind_with(after: :approve!) do
      checkout("storefront", OTHER)
      refused("add a button", dir: File.join(@tmp, "storefront"), code: NEWER)
    end
    assert_equal [["acme/storefront", OUT_OF_DATE]], one_pass(kinds: kinds)
    refute trusted?
    assert_empty @daemon.starts
  end
end
