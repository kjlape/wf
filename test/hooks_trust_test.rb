# frozen_string_literal: true

require "test_helper"

# Trust and step hooks 13: a run refused because nobody trusts its workflow
# asks for that through each hook that sends trust requests
# (Hooks::Kinds::Trust). One request, one item. Answers are in hooks_trust_approve_test.rb.
class HooksTrustTest < Minitest::Test
  include WfTestHelpers

  FAKE = File.expand_path("fixtures/wf-hook-fake", __dir__)
  DAY = 24 * 60 * 60
  OTHER = "#{HELLO}# another version\n".freeze
  EXPIRED = "Expired after 7 days. Nothing was trusted or started."
  GONE = "Closed: the project isn't where it was any more. Nothing was trusted or started."

  def setup
    @tmp = File.realpath(Dir.mktmpdir("wf-hooks-trust"))
    @env = { "XDG_STATE_HOME" => File.join(@tmp, "state"), "XDG_CONFIG_HOME" => File.join(@tmp, "config"),
             "HOME" => @tmp, "PATH" => ENV.fetch("PATH"), "LC_ALL" => "C.UTF-8" }
    @key = Wf::OwnerKey.init!(Wf::OwnerKey.dir(@env))
    @clock = Wf::FakeClock.new(Time.utc(2026, 12, 11, 9, 0, 0))
    @code = Wf::Bundle.new("workflow.rb" => HELLO)
    @calls = []
    @answers = {}
  end

  def teardown = FileUtils.rm_rf(@tmp)

  def waiting = Wf::Waiting.new(@env, clock: @clock)
  def trust = Wf::Trust.from_env(@env)
  def request = waiting.requests.fetch(0)
  def states = waiting.requests.flat_map { |r| r["runs"].map { |run| run["state"] } }
  def minutes(n) = @clock.sleep(n * 60)
  def days(n) = @clock.sleep(n * DAY)

  def checkout(name, source = HELLO)
    dir = File.join(@tmp, name)
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "workflow.rb"), source)
    dir
  end

  def root(project = "acme/storefront") = File.join(@tmp, "roots", project)

  # `wf run` refuses a run.
  def refused(words, project: "acme/storefront", dir: checkout("storefront"), code: @code, workflow: "fix", **over)
    origin(dir, project) if File.directory?(dir)
    waiting.keep(root: root(project), project: project, dir: dir, workflow: workflow, request: words, inputs: {}, bundle: code, **over)
  end

  # The daemon starts what waits for the code, once it's trusted: each run
  # with an id of its own, unless why says it didn't start.
  def started(why: {}, code: @code)
    trust.trust!(code.digest)
    path = Wf::Daemon::Paths.new(@env).lock
    FileUtils.mkdir_p(File.dirname(path))
    File.open(path, File::RDWR | File::CREAT) do |lock|
      lock.flock(File::LOCK_EX)
      n = 0
      ask = ->(r) { why[r["request"]] ? { "ok" => false, "error" => why[r["request"]] } : { "ok" => true, "run" => "r-#{n += 1}" } }
      Wf::Waiting::Start.new(@env, clock: @clock, ask: ask).call(code.digest)
    end
  end

  # One pass of a hook; the error that made it fail, or nil. @calls: its
  # calls, [verb, body]. @answers: a verb's result, or a block given the body.
  def pass(name: "fake", sends: %w[trust])
    @calls.clear
    call = lambda do |_hook, verb, body, protocol: nil, **|
      body = JSON.parse(JSON.generate(body))
      @calls << [verb, body]
      assert_equal 2, protocol, verb
      reply = @answers[verb]
      reply = reply.call(body) if reply.is_a?(Proc)
      raise reply if reply.is_a?(Exception)

      reply || { "forward" => { "ref" => "ref", "url" => "https://example.invalid/1" }, "poll" => { "signals" => [] } }.fetch(verb, {})
    end
    @pass = Wf::Hooks::Pass.new(hook(name, sends), env: @env, clock: @clock, key: @key, call: call).run
    nil
  rescue Wf::Hooks::Failed => e
    e.message
  end

  def hook(name, sends) = Wf::Hooks::Hook.new(name: name, adapter: "x", whitelist: %w[octocat], settings: {}, sends: sends)
  def calls(verb) = @calls.filter_map { |v, body| body if v == verb }
  def verbs = @calls.map(&:first)
  def sent = calls("forward").map { |b| b["item"] }
  def closed = calls("close").map { |b| b["outcome"]["text"] }
  def state(name = "fake") = Wf::Hooks::State.read(name, @env)
  def key(request = self.request) = "#{request["id"]}@#{request["project"]}"
  def item(name = "fake") = state(name).items[key]
  # What an item, or an added comment, says: its blocks' text.
  def words(of) = of["body"].map { |block| block.values.first }
  def shows(words) = "project    acme/storefront\nworkflow   fix\nrequest    #{words}"

  # -- going out --

  def test_a_refused_run_goes_out_once_where_the_hook_sends_trust
    refused("add a button")
    assert_nil pass(sends: %w[questions steps])
    assert_empty @calls

    assert_nil pass
    assert_equal %w[forward poll], verbs
    shown, = sent
    assert_equal ["trust", key, "acme/storefront", "Trust and run fix? (acme/storefront)", []],
                 shown.values_at("kind", "key", "project", "title", "choices")
    assert_includes words(shown), shows("add a button")
    assert_includes words(shown), HELLO
    assert_equal "React here\n\n👍 trust this workflow and start every run waiting on it\n👎 decline", shown["react"]
    assert_equal [{ "key" => key, "ref" => "ref", "kind" => "trust", "react" => true }], calls("poll").last["items"]
    assert_equal ["trust", root, "ref", @code.digest, %w[w-1]], item.values_at("kind", "root", "ref", "digest", "runs")
    assert_equal "2026-12-11T09:00:00Z", request["sent_at"]

    minutes(5)
    assert_nil pass
    assert_equal %w[poll], verbs
    assert_equal "2026-12-11T09:00:00Z", request["sent_at"]
  end

  # Through the daemon's own entry, with an adapter that's a program.
  def test_wf_hooks_poll_sends_it
    path = Wf::Config.path(@env)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, %([hooks.fake]\nadapter = "#{FAKE}"\nwhitelist = ["octocat"]\nsends = ["trust"]\n))
    log = File.join(@tmp, "log.jsonl")
    refused("add a button")
    out = StringIO.new
    code = Wf::CLI.start(%w[hooks poll], env: @env.merge("WF_HOOK_FAKE_LOG" => log), out: out, err: out, clock: @clock)
    assert_equal [0, "fake  forwarded 1\n"], [code, out.string]
    assert_equal [["forward", 2], ["poll", 2]], File.readlines(log, encoding: "UTF-8").map { |l| JSON.parse(l).values_at("verb", "protocol") }
    assert_equal "fake:#{key}", item["ref"]
  end

  def test_runs_refused_before_the_first_pass_share_the_first_page
    refused("add a button")
    refused("rename the menu")
    pass
    assert_equal 1, sent.size
    assert_empty ["Trust this workflow and start 2 runs?", shows("add a button"), shows("rename the menu")] - words(sent[0])
    assert_empty calls("add")
    assert_equal %w[w-1 w-2], item["runs"]
  end

  def test_code_trusted_before_the_pass_sends_nothing
    refused("add a button")
    trust.trust!(@code.digest)
    pass
    assert_empty @calls
  end

  # Nor when it's trusted while the pass is sending another.
  def test_code_trusted_during_the_pass_sends_nothing
    refused("add a button")
    other = Wf::Bundle.new("workflow.rb" => OTHER)
    refused("rename the menu", code: other, dir: checkout("another", OTHER))
    @answers["forward"] = ->(_) { trust.trust!(other.digest) && { "ref" => "ref", "url" => "u" } }
    pass
    assert_equal ["add a button"], sent.map { |i| words(i).join("\n")[/request    (.+)/, 1] }
  end

  def test_a_request_whose_runs_left_sends_nothing
    dir = checkout("storefront")
    refused("add a button", dir: dir)
    FileUtils.rm_rf(dir)
    pass
    assert_empty @calls, "its directory is gone"

    refused("another")
    waiting.change { |requests| requests[0]["runs"].each { |r| r["state"] = "withdrawn" } }
    pass
    assert_empty @calls
  end

  def test_code_that_cannot_be_read_back_whole_sends_nothing
    refused("add a button")
    File.binwrite(File.join(Wf::Waiting.dir(@env), "code", @code.digest), OTHER)
    assert_nil pass
    assert_empty @calls
  end

  def test_two_hooks_each_get_an_item
    refused("add a button")
    pass(name: "one")
    minutes(5)
    pass(name: "two")
    assert_equal 1, sent.size
    assert_equal ["ref", "ref"], [item("one")["ref"], item("two")["ref"]]
    assert_equal "2026-12-11T09:00:00Z", request["sent_at"]
  end

  def test_two_projects_with_the_same_code_each_get_their_own
    refused("add a button")
    refused("add a page", project: "example/app", dir: checkout("app"))
    pass
    assert_equal ["acme/storefront", "example/app"], sent.map { |i| i["project"] }
    assert_equal 2, sent.map { |i| i["key"] }.uniq.size
    refute_includes words(sent[0]).join, "add a page"
    refute_includes words(sent[1]).join, "add a button"
  end

  def test_a_project_never_run_before_goes_out_too
    refused("add a button")
    refute Dir.exist?(root)
    pass
    assert_equal 1, sent.size
    refute Dir.exist?(root)
  end

  # -- what changed --

  # A run of the code, in that directory's project.
  def ran(code, dir, run: "r-1")
    store = Wf::Store.new(root, clock: @clock)
    store.append(run, type: "workflow.bound", author: "runner", payload: { workflow: "fix", digest: store.put_blob(code.bytes) })
    store.append(run, type: "run.started", author: "runner", payload: { cause: "start", dir: dir })
    trust.trust!(code.digest)
  end

  def test_it_shows_what_changed_since_the_version_the_project_last_ran
    dir = checkout("storefront")
    ran(Wf::Bundle.new("workflow.rb" => OTHER), dir)
    refused("add a button", project: "storefront")
    waiting.change { |requests| requests[0]["root"] = root }
    pass
    assert_includes words(sent[0]).join, "-# another version\n"
  end

  # One state root may have the runs of several projects (WF_STATE_DIR, which
  # an agent's own wf run has): no project's code goes to another's tracker.
  def test_another_projects_code_is_never_what_it_changed_from
    ran(Wf::Bundle.new("workflow.rb" => OTHER), checkout("another"))
    refused("add a button", project: "storefront")
    waiting.change { |requests| requests[0]["root"] = root }
    pass
    assert_includes words(sent[0]), "The workflow, in full:"
    refute_includes words(sent[0]).join, "another version"
  end

  # -- what the adapter says --

  def test_a_page_too_long_goes_out_without_the_react_comment
    refused("add a button")
    @answers["forward"] = ->(b) { b["item"]["react"] ? { "too_long" => true } : { "ref" => "ref", "url" => "u" } }
    assert_nil pass
    assert_equal 2, sent.size
    assert_equal ["Trust and run fix? (acme/storefront)", key, []], sent[1].values_at("title", "key", "choices")
    assert_includes words(sent[1]).last, "wf trust #{@code.digest}"
    refute_includes words(sent[1]), HELLO
    assert_equal [{ "key" => key, "ref" => "ref", "kind" => "trust" }], calls("poll").last["items"]
    assert item["too_long"]

    refused("rename the menu")
    pass
    assert_equal "It starts once the workflow is trusted in wf.", words(calls("add")[0]["add"]).last
  end

  def test_a_hook_that_refuses_it_says_why
    refused("add a button")
    @answers["forward"] = Wf::Hooks::Refused.new("example/inbox is public")
    assert_nil pass
    assert_equal({ key => "example/inbox is public" }, state.not_forwarded)
    assert_nil request["sent_at"]
    @answers.clear
    pass
    assert_equal [1, {}], [sent.size, state.not_forwarded]
  end

  # -- ten a day --

  LIMIT = "10 trust requests were sent for this project in the last day"

  def test_the_eleventh_request_of_a_day_is_not_sent
    11.times { |n| refused("add a button", root: "/roots/#{n}") }
    refused("add a page", project: "example/app", dir: checkout("app"))
    late = waiting.requests[10]
    %w[one two].each do |name|
      assert_nil pass(name: name)
      assert_equal waiting.requests.map { |r| key(r) } - [key(late)], sent.map { |i| i["key"] }
      assert_equal({ key(late) => LIMIT }, state(name).not_forwarded)
    end
    assert_nil waiting.requests[10]["sent_at"]
    days(1.1)
    pass(name: "one")
    assert_equal [key(late)], sent.map { |i| i["key"] }
  end

  def test_one_the_hook_refuses_is_not_one_of_the_ten
    refused("add a button")
    @answers["forward"] = Wf::Hooks::Refused.new("no repo for acme/storefront")
    pass
    assert_nil request["sends"]
    @answers["forward"] = ->(_) { { "too_long" => true } }
    pass
    assert_nil request["sends"]
    # One that may have been posted is.
    @answers["forward"] = Wf::Hooks::TimedOut.new("no result in 60s")
    2.times { pass }
    assert_equal 1, request["sends"].size
    @answers["forward"] = half_made
    pass
    assert_equal 1, request["sends"].size
  end

  # An adapter may have posted some of it, or all: then what it posts next has
  # to be the rest of the same thing.
  def test_what_is_sent_again_after_a_failure_is_what_was_sent_before
    dir = checkout("storefront")
    refused("add a button", dir: dir)
    @answers["forward"] = Wf::Hooks::TimedOut.new("no result in 60s")
    assert_equal "no result in 60s", pass
    first = sent[0]
    refused("rename the menu")
    ran(Wf::Bundle.new("workflow.rb" => OTHER), dir)
    @answers.clear
    assert_nil pass
    assert_equal [first], sent
    assert_equal [shows("rename the menu")[/workflow.*/m]], calls("add").map { |b| words(b["add"])[1] }
    assert_empty state.drafts
  end

  def test_a_request_never_sent_leaves_nothing_behind
    refused("add a button")
    @answers["forward"] = Wf::Hooks::Refused.new("no")
    pass
    assert_equal [key], state.drafts.keys
    trust.trust!(@code.digest)
    pass
    assert_empty state.drafts
  end

  # -- half made --

  # The adapter says it made the item but not all of it.
  def half_made = Wf::Hooks::Refused.new("HTTP 502", ref: "ref", url: "u")

  def test_an_item_left_half_made_is_sent_again_until_it_is_whole
    refused("add a button")
    @answers["forward"] = half_made
    pass
    first = sent[0]
    refused("rename the menu")
    pass
    assert_equal [%w[forward], [first]], [verbs, sent], "neither polled nor added to"
    @answers.clear
    assert_nil pass
    assert_equal [%w[forward add poll], [first]], [verbs, sent]
    assert_equal [@code.digest, %w[w-1 w-2], nil], item.values_at("digest", "runs", "unfinished")
  end

  def test_an_item_left_half_made_closes_with_its_request
    refused("add a button")
    @answers["forward"] = half_made
    pass
    started
    pass
    assert_equal [%w[close], ["Trusted in wf. Started run r-1."]], [verbs, closed]
  end

  # -- runs added --

  def test_a_second_run_is_added_to_the_open_item_once
    refused("add a button")
    pass
    refused("rename the menu", branch: "main")
    pass
    assert_equal %w[add poll], verbs
    added, = calls("add")
    assert_equal({ "key" => key, "ref" => "ref" }, added["item"])
    assert_equal "w-2", added["add"]["id"]
    assert_equal ["Also waiting:", "workflow   fix\nrequest    rename the menu\nbranch     main",
                  "A 👍 above now starts this run too, and a 👎 declines it."], words(added["add"])
    refused("rename the menu")
    pass
    assert_equal %w[poll], verbs
  end

  def test_a_run_that_could_not_be_added_is_tried_again
    refused("add a button")
    pass
    refused("rename the menu")
    refused("drop the API")
    @answers["add"] = Wf::Hooks::Failed.new("exit 1")
    assert_equal "exit 1", pass
    assert_equal 1, calls("add").size
    # A run that isn't there whole isn't taken for there.
    @answers["add"] = { "too_long" => true }
    assert_equal "too long to show", pass
    @answers.clear
    assert_nil pass
    assert_equal %w[w-2 w-3], calls("add").map { |b| b["add"]["id"] }
  end

  def test_no_run_is_added_once_the_code_is_trusted_or_the_hook_sends_no_more
    refused("add a button")
    pass
    refused("rename the menu")
    pass(sends: %w[questions])
    assert_equal %w[poll], verbs
    trust.trust!(@code.digest)
    pass
    assert_equal %w[poll], verbs
  end

  def test_what_its_posts_say_is_kept
    refused("add a button")
    @answers["forward"] = { "ref" => "ref", "url" => "u", "posts" => { "item" => "a", "react" => "b" }, "parts" => 1 }
    pass
    assert_equal({ "item" => "a", "react" => "b" }, item["posts"])
    refused("rename the menu")
    @answers["add"] = { "posts" => { "added w-2" => "c" }, "parts" => 1 }
    pass
    assert_equal({ "item" => "a", "react" => "b", "added w-2" => "c" }, item["posts"])
  end

  # -- the end --

  def test_trusting_in_wf_closes_it_saying_what_started
    refused("add a button")
    pass
    started
    pass
    assert_equal ["Trusted in wf. Started run r-1."], closed
    assert item["closed_at"]
    pass
    assert_empty @calls
  end

  def test_a_run_that_did_not_start_is_said_with_why
    refused("add a button")
    pass
    started(why: { "add a button" => "wf: no workflow :fix" })
    pass
    assert_equal ["Trusted in wf, but the run didn't start: no workflow :fix"], closed
  end

  def test_a_run_that_may_have_started_is_said
    refused("add a button")
    pass
    waiting.claim(request, request["runs"][0])
    started
    pass
    assert_equal ["Trusted in wf. The run may have started: wf stopped while it was starting"], closed
  end

  def test_a_run_of_several_that_may_have_started_is_said
    refused("add a button")
    refused("raise the limit")
    pass
    waiting.claim(request, request["runs"][0])
    started
    pass
    assert_equal [<<~TEXT.chomp], closed
      Trusted in wf. Started 1 of 2 runs.

      - may have started: fix, "add a button": wf stopped while it was starting
      - r-1: fix, "raise the limit"
    TEXT
  end

  def test_a_run_whose_workflow_changed_is_said
    refused("add a button", dir: checkout("storefront", OTHER))
    pass
    started
    pass
    assert_equal ["Trusted in wf, but the run didn't start: its workflow has changed since"], closed
  end

  def test_it_stays_open_until_every_run_is_settled
    refused("add a button")
    pass
    trust.trust!(@code.digest)
    pass
    assert_empty calls("close"), "its runs wait for the daemon"
    waiting.claim(request, request["runs"][0])
    pass
    assert_empty calls("close"), "its run is being started"
  end

  def test_several_runs_are_listed
    newer = checkout("newer", OTHER)
    refused("add a button")
    refused("raise the limit", workflow: "fxi")
    refused("drop the old API", workflow: "gated", dir: newer)
    refused("one more", dir: checkout("newer still", OTHER))
    refused("by hand")
    pass
    waiting.withdraw(dir: checkout("storefront"), workflow: "fix", request: "by hand", inputs: {}, digest: @code.digest)
    refused("drop the old API", workflow: "gated", dir: newer, code: Wf::Bundle.new("workflow.rb" => OTHER))
    started(why: { "raise the limit" => "wf: no workflow :fxi" })
    @answers["forward"] = Wf::Hooks::Refused.new("not now")
    pass
    assert_equal [<<~TEXT.chomp], closed
      Trusted in wf. Started 1 of 4 runs.

      - r-1: fix, "add a button"
      - not started: fxi, "raise the limit": no workflow :fxi
      - waiting on a new request: gated, "drop the old API": its workflow has changed since
      - not started: fix, "one more": its workflow has changed since
    TEXT
  end

  # Typed by hand, the code trusted: nothing of it started by itself.
  def test_a_request_whose_runs_were_all_typed_by_hand
    refused("add a button")
    pass
    trust.trust!(@code.digest)
    waiting.withdraw(dir: checkout("storefront"), workflow: "fix", request: "add a button", inputs: {}, digest: @code.digest)
    pass
    assert_equal ["Trusted in wf."], closed
  end

  # A service reads its closing comment as markup, where a run's words could
  # mention strangers, hide what follows or pass for wf's.
  def test_a_runs_words_are_no_markup_in_the_closing_comment
    refused("ask @octocat in #42 <!-- `x` [a](https://b) ~~no~~ snake_case\n\n- r-9: fix‮")
    refused("x" * 300, workflow: "*bold*")
    pass
    started(why: { "x" * 300 => "_why_ #{"y" * 300}" })
    pass
    lines = closed[0].lines(chomp: true)
    assert_equal 4, lines.size
    assert_equal '- r-1: fix, "ask <U+0040>octocat in <U+0023>42 <U+003C>!-- <U+0060>x<U+0060> <U+005B>a<U+005D>(https<U+003A>//b) ' \
                 '<U+007E><U+007E>no<U+007E><U+007E> snake_case - r-9: fix<U+202E>"', lines[2]
    assert_equal "- not started: <U+002A>bold<U+002A>, \"#{"x" * 199}…\": its reason stays on the machine, in wf's output", lines[3]
  end

  def test_it_expires_after_seven_days_and_its_runs_never_start
    refused("add a button")
    days(1)
    pass
    days(6.9)
    pass
    assert_empty calls("close"), "seven days from when it was sent"
    days(0.2)
    pass
    assert_equal [EXPIRED], closed
    assert_equal [%w[expired], "expired"], [states, request["ended"]]
    assert_empty started
    assert_equal %w[expired], states
  end

  # Trusted with no daemon to start its run, until it expired.
  def test_one_trusted_in_time_whose_run_expired_does_not_say_nothing_was_trusted
    refused("add a button")
    pass
    trust.trust!(@code.digest)
    days(8)
    pass
    assert_equal ["Trusted in wf, but the run didn't start: it expired after 7 days"], closed
  end

  def test_a_refusal_after_expiring_asks_again
    refused("add a button")
    pass
    old = key
    days(8)
    pass
    assert_equal :asked, refused("add a button")
    pass
    assert_equal 1, sent.size
    refute_equal old, sent[0]["key"]
  end

  def test_a_directory_gone_closes_it
    dir = checkout("storefront")
    refused("add a button", dir: dir)
    refused("rename the menu", dir: checkout("another"))
    pass
    FileUtils.rm_rf(dir)
    pass
    assert_empty calls("close"), "one of its runs' is there"
    FileUtils.rm_rf(checkout("another"))
    pass
    assert_equal [GONE], closed

    checkout("storefront")
    assert_equal :asked, refused("add a button"), "it's asked again when it's back"
  end

  # wf keeps a request that ended for 7 days only, or somebody removed them all.
  def test_an_item_whose_request_is_gone_ends
    refused("add a button")
    pass
    FileUtils.rm_rf(Wf::Waiting.dir(@env))
    assert_nil pass
    assert_equal %w[poll], verbs
    days(8)
    pass
    assert_equal [EXPIRED], closed
  end

  def test_an_item_whose_request_is_gone_and_its_code_trusted_ends
    refused("add a button")
    pass
    FileUtils.rm_rf(Wf::Waiting.dir(@env))
    trust.trust!(@code.digest)
    pass
    assert_equal ["Trusted in wf."], closed
  end

  # -- deleted on the service --

  def test_a_deleted_item_is_not_sent_again_until_another_refusal
    refused("add a button")
    pass
    @answers["poll"] = { "signals" => [], "gone" => [key] }
    pass
    @answers.clear
    minutes(5)
    refused("rename the menu", project: "example/app", dir: checkout("app"))
    pass
    assert_equal ["example/app"], sent.map { |i| i["project"] }
    pass
    assert_equal [1, %w[example/app]], [calls("poll").size, calls("poll")[0]["items"].map { |i| i["key"].split("@").last }]

    minutes(5)
    refused("add a button")
    pass
    assert_equal ["acme/storefront"], sent.map { |i| i["project"] }
    assert_nil item["gone_at"]
    assert_equal "2026-12-11T09:10:00Z", request["sent_at"], "its 7 days start over"
    pass
    assert_equal %w[poll], verbs
  end

  def test_a_deleted_items_request_expires_all_the_same
    refused("add a button")
    pass
    @answers["poll"] = { "signals" => [], "gone" => [key] }
    pass
    days(8)
    pass
    assert_equal [[], "expired"], [calls("close"), request["ended"]]
  end
end
