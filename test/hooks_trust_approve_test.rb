# frozen_string_literal: true

require "test_helper"
require "socket"

# Trust and step hooks 14: a 👍 on a trust request's "React here" trusts the
# code it shows, and starts every run that waits for that (Hooks::Kinds::Trust,
# with the adapter and the daemon's end of its socket stood in for).
class HooksTrustApproveTest < Minitest::Test
  include WfTestHelpers

  OTHER = "#{HELLO}# another version\n".freeze
  POSTS = { "item" => "f-item", "react" => "f-react" }.freeze

  # A daemon as its clients see one. asked: each start it was asked for;
  # answers: a request's text => what it answers instead of starting it.
  class Daemon
    attr_reader :asked, :answers

    def initialize(env)
      @paths = Wf::Daemon::Paths.new(env).prepare!
      @lock = File.open(@paths.lock, File::RDWR | File::CREAT).tap { |f| f.flock(File::LOCK_EX) }
      @server = UNIXServer.new(@paths.socket)
      @asked = Queue.new
      @answers = {}
      @thread = Thread.new { loop { Thread.new(@server.accept) { |sock| serve(sock) } } }
    end

    def stop
      @thread.kill.join
      @server.close
      FileUtils.rm_f(@paths.socket)
      @lock.close
    end

    def starts = Array.new(@asked.size) { @asked.pop }

    private

    def serve(sock)
      request = JSON.parse(sock.gets)
      sock.puts JSON.generate(request["op"] == "start" ? start(request) : { "ok" => true })
      sock.close
    end

    def start(request)
      @asked << request
      @answers[request["request"]] || { "ok" => true, "run" => "r-#{request["request"].tr(" ", "-")}" }
    end
  end

  def setup
    @tmp = File.realpath(Dir.mktmpdir("wfh")) # short: a socket's path may have 107 bytes
    @env = { "XDG_STATE_HOME" => File.join(@tmp, "s"), "XDG_CONFIG_HOME" => File.join(@tmp, "c"), "HOME" => @tmp,
             "PATH" => ENV.fetch("PATH"), "LC_ALL" => "C.UTF-8" }
    @key = Wf::OwnerKey.init!(Wf::OwnerKey.dir(@env))
    @clock = Wf::FakeClock.new(Time.utc(2026, 12, 11, 9, 0, 0))
    @code = Wf::Bundle.new("workflow.rb" => HELLO)
    @posts = Hash.new { |all, key| all[key] = POSTS.dup } # what wf's posts on an item say now
    @signals = []
    @answers = {}
    @daemon = Daemon.new(@env)
  end

  def teardown
    @daemon&.stop
    FileUtils.rm_rf(@tmp)
  end

  def daemon_down = @daemon = @daemon.stop && nil
  def waiting = Wf::Waiting.new(@env, clock: @clock)
  def trust = Wf::Trust.from_env(@env)
  def trusted?(code = @code) = trust.trusted?(code.digest)
  def request(project = "acme/storefront") = waiting.requests.find { |r| r["project"] == project }
  def states = waiting.requests.flat_map { |r| r["runs"] }.to_h { |run| [run["request"], run["state"]] }
  def key(project = "acme/storefront") = "#{request(project)["id"]}@#{project}"
  def state(name = "github") = Wf::Hooks::State.read(name, @env)
  def item(name = "github") = state(name).items[key]
  def minutes(n) = @clock.sleep(n * 60)

  def checkout(name, source = HELLO)
    dir = File.join(@tmp, name)
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "workflow.rb"), source)
    dir
  end

  def refused(words, project: "acme/storefront", dir: checkout("storefront"), code: @code, **over)
    waiting.keep(root: File.join(@tmp, "roots", project), project: project, dir: dir, workflow: "fix", request: words,
                 inputs: {}, bundle: code, **over)
  end

  # One pass of a hook: what it closed items with, [[key's project, text]].
  # It raises what made the hook fail.
  def one_pass(name: "github", sends: %w[trust], kinds: Wf::Hooks::Kinds::ALL, whitelist: %w[octocat])
    closed = []
    call = lambda do |_hook, verb, body, **|
      body = JSON.parse(JSON.generate(body))
      closed << [body.dig("item", "key").split("@").last, body["outcome"]["text"]] if verb == "close"
      reply = @answers.fetch(verb) { answer(verb, body) }
      raise reply if reply.is_a?(Exception)

      JSON.parse(JSON.generate(reply))
    end
    hook = Wf::Hooks::Hook.new(name: name, adapter: "x", whitelist: whitelist, settings: {}, sends: sends)
    @pass = Wf::Hooks::Pass.new(hook, env: @env, clock: @clock, key: @key, call: call, kinds: kinds)
    @pass.run
    closed
  end

  # An adapter that does as it should.
  def answer(verb, body)
    case verb
    when "forward" then { ref: "ref", url: "https://example.invalid/1", posts: @posts[body["item"]["key"]] }
    when "add"
      added = { "added #{body["add"]["id"]}" => "f-added" }
      @posts[body["item"]["key"]].update(added)
      { posts: added }
    when "poll" then { signals: @signals, posts: @posts.slice(*body["items"].map { |i| i["key"] }) }
    else {}
    end
  end

  # What's on an item from here on: its "React here", and reactions to it.
  def said(*reactions, key: self.key)
    react = { "key" => key, "kind" => "comment", "id" => "r", "author" => "wf-bot", "text" => "React here",
              "at" => "2026-12-11T09:00:00Z", "react" => true }
    @signals = [react, *reactions.map { |r| { "key" => key, **r } }]
  end

  def up(by: "octocat", minute: 1, on: "r")
    { "kind" => "thumbs_up", "comment_id" => on, "by" => by, "at" => format("2026-12-11T09:%02d:00Z", minute) }
  end

  def down(**) = up(**).merge("kind" => "thumbs_down")

  # A request that's out.
  def asked(words = "add a button", **)
    refused(words, **)
    assert_empty one_pass
  end

  def assert_nothing(state = "waiting", words = "add a button")
    refute trusted?, "it was trusted"
    assert_empty @daemon.starts if @daemon
    assert_equal state, states[words]
  end

  # -- approving --

  def test_a_thumbs_up_trusts_the_code_shown_and_starts_the_run
    asked
    said(up)
    assert_equal [["acme/storefront", "Approved via github (octocat). Started run r-add-a-button."]], one_pass
    assert trusted?
    start, = starts = @daemon.starts
    assert_equal 1, starts.size
    # In the daemon's environment, whatever was asked with.
    assert_equal({ "op" => "start", "root" => File.join(@tmp, "roots/acme/storefront"), "dir" => File.join(@tmp, "storefront"),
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
    assert_equal({ "add a button" => "started", "rename the menu" => "outdated" }, states)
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

  def test_an_earlier_thumbs_down_means_no_thumbs_up_counts
    asked
    said(down(minute: 1), up(minute: 2))
    assert_empty one_pass
    assert_nothing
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

  def test_it_does_not_count_once_no_run_waits
    asked
    waiting.withdraw(dir: checkout("storefront"), workflow: "fix", request: "add a button", inputs: {}, digest: @code.digest)
    said(up)
    one_pass
    assert_nothing("withdrawn")
  end

  # -- code that isn't what was shown --

  def test_code_changed_since_is_neither_trusted_nor_started
    asked
    checkout("storefront", OTHER)
    said(up)
    assert_empty one_pass
    assert_nothing
    # Not even to code that's trusted already.
    trust.trust!(Wf::Bundle.new("workflow.rb" => OTHER).digest)
    assert_empty one_pass
    assert_nothing
  end

  # The kind, made to do something just before or after the code is trusted.
  def kinds(before: -> {}, after: -> {})
    watched = Struct.new(:trust) do
      def trusted?(...) = trust.trusted?(...)
      def dir = trust.dir
    end
    kind = Class.new(Wf::Hooks::Kinds::Trust)
    kind.define_method(:trust) do
      watched.new(super()).tap do |t|
        t.define_singleton_method(:trust!) do |*args, **opts|
          before.call
          trust.trust!(*args, **opts).tap { after.call }
        end
      end
    end
    [kind]
  end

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

  def test_a_post_edited_or_deleted_stops_it
    asked
    said(up)
    @posts[key]["item"] = "f-edited"
    assert_empty one_pass
    assert_nothing
    @posts[key] = { "react" => "f-react" }
    assert_empty one_pass
    assert_nothing
  end

  def test_an_added_runs_post_edited_or_deleted_stops_it
    asked
    refused("rename the menu")
    one_pass
    said(up)
    @posts[key]["added w-2"] = "f-edited"
    assert_empty one_pass
    assert_nothing
    @posts[key].delete("added w-2")
    assert_empty one_pass
    assert_nothing
  end

  # The service still reports reactions to a "React here" that was hidden.
  def test_a_react_comment_missing_from_the_posts_stops_it
    asked
    said(up)
    @posts[key].delete("react")
    assert_empty one_pass
    assert_nothing
  end

  # An add names its own posts only, of which there may be several.
  def test_every_part_of_an_added_run_is_checked_beside_the_rest
    asked
    added = { "added w-2" => "f-added", "added w-2 part 2" => "f-more" }
    @answers["add"] = { posts: added }
    refused("rename the menu")
    one_pass
    assert_equal POSTS.merge(added), item["posts"]
    said(up)
    @posts[key] = { **POSTS, **added, "added w-2 part 2" => "f-edited" }
    assert_empty one_pass
    assert_nothing
    @posts[key] = { **POSTS, **added }
    assert_equal 1, one_pass.size
    assert trusted?
  end

  # One whose add got no result, say.
  def test_a_post_wf_does_not_know_of_is_no_edit
    asked
    said(up)
    @posts[key]["added w-9"] = "f"
    assert_equal 1, one_pass.size
    assert trusted?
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

  def test_nor_one_with_an_added_run_whose_post_it_did_not_give
    asked
    @answers["add"] = { posts: { "added w-9" => "x" } }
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
    forward = ->(body) { body["item"]["react"] ? { too_long: true } : { ref: "ref", url: "u", posts: POSTS } }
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
    said(down)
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

  def test_a_held_one_whose_giver_then_declines_trusts_nothing
    asked
    daemon_down
    said(up)
    one_pass
    @daemon = Daemon.new(@env)
    said(up(minute: 1), down(minute: 2))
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
