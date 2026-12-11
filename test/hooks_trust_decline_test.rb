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
end
