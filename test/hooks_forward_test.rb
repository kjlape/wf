# frozen_string_literal: true

require "test_helper"

# Inbox hooks 02: `wf hooks poll` forwards every open question on the machine
# to every configured hook once (Hooks::Pass, forward phase), through the fake
# adapter (test/fixtures/wf-hook-fake), and keeps the remote item in the
# hook's state file. A failing adapter makes the hook failing; one question
# the adapter refuses ({error}) is only not forwarded, and tried again.
class HooksForwardTest < Minitest::Test
  include WfTestHelpers

  FAKE = File.expand_path("fixtures/wf-hook-fake", __dir__)
  OPTIONS = [{ "label" => "Spaces", "description" => "matches the rest of the repo" },
             { "label" => "Tabs", "description" => nil }].freeze

  def setup
    @tmp = File.realpath(Dir.mktmpdir("wf-hooks-forward"))
    @env = { "XDG_STATE_HOME" => File.join(@tmp, "state"), "XDG_CONFIG_HOME" => File.join(@tmp, "config"),
             "HOME" => @tmp, "PATH" => ENV.fetch("PATH"),
             "WF_HOOK_FAKE_LOG" => File.join(@tmp, "log.jsonl"), "WF_HOOK_FAKE_SCRIPT" => File.join(@tmp, "script.json") }
    @key = Wf::OwnerKey.init!(Wf::OwnerKey.dir(@env))
    @clock = Wf::FakeClock.new
    @stores = {}
    config(%([hooks.fake]\nadapter = "#{FAKE}"\nwhitelist = ["octocat"]\nboard = "Agent questions"\n))
  end

  def teardown = FileUtils.rm_rf(@tmp)

  def config(text)
    path = Wf::Config.path(@env)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, text)
  end

  def script(entries) = File.write(@env["WF_HOOK_FAKE_SCRIPT"], JSON.generate(entries))

  # A project root noted on this machine, as a run in it would note it.
  def store(name)
    @stores[name] ||= begin
      root = File.join(@tmp, "roots", name)
      FileUtils.mkdir_p(File.join(root, "runs"))
      Wf::Projects.new(@env).note(Struct.new(:name, :state_root, :checkout).new(name, root, File.join(@tmp, name)))
      Wf::Store.new(root, clock: @clock)
    end
  end

  def append(st, run, type, payload, author: "runner") = st.append(run, type: type, author: author, payload: payload)

  # An agent's open question in run `run` of project `name`, at seq 6.
  def asked(name, run, text: "Tabs or spaces for the config file?", options: OPTIONS, key_id: @key.key_id)
    st = store(name)
    append(st, run, "workflow.bound", { "workflow" => "fix", "digest" => "d" })
    append(st, run, "run.started", { "cause" => "start" })
    append(st, run, "principal.bound", { "role" => "owner", "key_id" => key_id, "public_key" => @key.public_key })
    append(st, run, "step.entered", { "from" => nil, "to" => "build", "trigger" => "start", "turn" => 0, "script" => false })
    append(st, run, "turn.started", { "role" => "dev", "turn" => 1 })
    append(st, run, "question.asked", { "step" => "build", "turn" => 1, "text_ref" => st.put_blob(text), "options" => options },
           author: "agent:#{run}/dev")
  end

  # Runs the block while each [project, run] is live (its runner's lock held).
  def live(pairs, &block)
    return block.call if pairs.empty?

    (name, run), *rest = pairs
    store(name).hold_run(run) { live(rest, &block) }
  end

  def wf_poll(live: [])
    out = StringIO.new
    err = StringIO.new
    code = live(live) { Wf::CLI.start(%w[hooks poll], env: @env, out: out, err: err, clock: @clock) }
    [code, out.string, err.string]
  end

  # The forward requests (a pass polls too, hooks_poll_test.rb).
  def logged
    path = @env["WF_HOOK_FAKE_LOG"]
    requests = File.exist?(path) ? File.readlines(path).map { |l| JSON.parse(l) } : []
    requests.select { |r| r["verb"] == "forward" }
  end

  def state = Wf::Hooks::State.read("fake", @env)
  def hook = Wf::Config.load(@env).hooks.first

  def test_an_open_question_is_forwarded_once_with_every_field
    asked("alpha", "r-1")
    @clock.sleep(30)
    script("forward" => { "ref" => "example/inbox#12", "url" => "https://example.invalid/12" })
    assert_equal [0, "fake  forwarded 1\n", ""], wf_poll(live: [%w[alpha r-1]])

    req, = logged
    assert_equal({ "protocol" => 1, "verb" => "forward", "hook" => { "name" => "fake", "settings" => { "board" => "Agent questions" } },
                   "question" => { "key" => "r-1:6@alpha", "project" => "alpha", "run" => "r-1", "seq" => 6,
                                   "workflow" => "fix", "step" => "build", "role" => "dev",
                                   "text" => "Tabs or spaces for the config file?", "options" => OPTIONS,
                                   "asked_at" => "2026-11-16T22:00:00Z" } }, req)
    assert_equal({ "r-1:6@alpha" => { "root" => store("alpha").root, "ref" => "example/inbox#12",
                                      "url" => "https://example.invalid/12", "forwarded_at" => "2026-11-16T22:00:30Z" } },
                 state.items)
    assert_equal ["2026-11-16T22:00:30Z", nil, nil], [state.last_poll, state.error, state.failing_since]

    # A second pass forwards nothing.
    assert_equal [0, "fake  forwarded 0\n", ""], wf_poll(live: [%w[alpha r-1]])
    assert_equal 1, logged.size
  end

  def test_a_question_in_a_second_project_is_forwarded_with_its_own_key
    asked("alpha", "r-1")
    wf_poll(live: [%w[alpha r-1]])
    asked("beta", "r-1", text: "Which port?", options: nil)
    assert_equal [0, "fake  forwarded 1\n", ""], wf_poll(live: [%w[alpha r-1], %w[beta r-1]])

    keys = logged.map { |r| r.dig("question", "key") }
    assert_equal ["r-1:6@alpha", "r-1:6@beta"], keys
    assert_equal ["beta", "Which port?", []], logged.last["question"].values_at("project", "text", "options")
    assert_equal({ "root" => store("beta").root, "ref" => "fake:r-1:6@beta", "url" => "https://example.invalid/fake/r-1:6@beta",
                   "forwarded_at" => "2026-11-16T22:00:00Z" }, state.items["r-1:6@beta"])
  end

  # alpha's root noted again at another path, as when a container mounts the
  # state directory twice (a symlink stands in), under a name that sorts
  # first and a project name of its own.
  def note_mount(target = store("alpha").root)
    mount = File.join(@tmp, "a-mount", File.basename(target))
    FileUtils.mkdir_p(File.dirname(mount))
    File.symlink(target, mount)
    Wf::Projects.new(@env).note(Struct.new(:name, :state_root, :checkout).new("mounted", mount, @tmp))
    mount
  end

  def test_a_root_at_two_paths_forwards_its_question_once_whichever_path_is_listed
    asked("alpha", "r-1")
    assert_equal [0, "fake  forwarded 1\n", ""], wf_poll(live: [%w[alpha r-1]])
    mount = note_mount
    assert_equal [mount], Wf::Stores.machine(env: @env, clock: @clock).roots.map { |r| r.store.root }
    assert_equal [0, "fake  forwarded 0\n", ""], wf_poll(live: [%w[alpha r-1]])
    assert_equal({ "r-1:6@alpha" => store("alpha").root }, state.items.transform_values { |i| i["root"] })
  end

  # The path an item went out under is gone (the mount is not there now):
  # its item follows the root to the path it is listed under.
  def test_an_item_whose_roots_path_is_gone_follows_it_to_its_other_path
    asked("alpha", "r-1")
    wf_poll(live: [%w[alpha r-1]])
    old = store("alpha").root
    moved = File.join(@tmp, "elsewhere", "alpha")
    FileUtils.mkdir_p(File.dirname(moved))
    File.rename(old, moved)
    mount = note_mount(moved)
    @stores["alpha"] = Wf::Store.new(moved, clock: @clock)
    assert_equal [0, "fake  forwarded 0\n", ""], wf_poll(live: [%w[alpha r-1]])
    assert_equal({ "r-1:6@alpha" => mount }, state.items.transform_values { |i| i["root"] })

    at = "2026-12-10T10:00:00Z"
    script("poll" => { "signals" => [{ "key" => "r-1:6@alpha", "kind" => "comment", "id" => "c1", "author" => "octocat",
                                       "text" => "Tabs", "at" => at, "option" => nil },
                                     { "key" => "r-1:6@alpha", "kind" => "thumbs_up", "comment_id" => "c1",
                                       "by" => "octocat", "at" => at }] })
    assert_equal [0, "fake  forwarded 0, answered 1, closed 1\n", ""], wf_poll(live: [%w[alpha r-1]])
  end

  # Another project's run of the same id is not taken for it.
  def test_an_item_whose_run_is_gone_is_not_moved_to_another_project
    asked("alpha", "r-1")
    wf_poll(live: [%w[alpha r-1]])
    asked("beta", "r-1")
    FileUtils.rm_rf(store("alpha").root)
    wf_poll(live: [%w[beta r-1]])
    assert_equal %w[r-1:6@alpha r-1:6@beta], state.items.keys
    assert_equal store("alpha").root, state.items["r-1:6@alpha"]["root"]
  end

  def test_no_question_that_is_answered_dead_or_bound_to_another_key_is_forwarded
    asked("alpha", "r-1")
    asked("alpha", "r-2")
    asked("alpha", "r-3", key_id: "someone-else")
    store("alpha").hold_run("r-1") { Wf::Actions::Reply.call(store: store("alpha"), run: "r-1", text: "Spaces.", key: @key) }
    assert_equal [0, "fake  forwarded 0\n", ""], wf_poll(live: [%w[alpha r-1], %w[alpha r-3]])
    assert_equal [], logged

    # A question whose step has ended (closed) is not forwarded either.
    append(store("alpha"), "r-2", "step.entered", { "from" => "build", "to" => "review", "trigger" => "done", "turn" => 1,
                                                     "script" => false })
    assert_equal [0, "fake  forwarded 0\n", ""], wf_poll(live: [%w[alpha r-2]])
  end

  def test_no_hooks_and_no_owner_key
    config("")
    code, out, = wf_poll
    assert_equal [0, "wf: no hooks configured in ~/config/wf/config.toml\n"], [code, out.lines.first]

    FileUtils.rm_rf(Wf::OwnerKey.dir(@env))
    code, out, err = wf_poll
    assert_equal [64, ""], [code, out]
    assert_equal "wf: there is no owner key in #{Wf::OwnerKey.dir(@env)}. Run: wf owner init\n", err
  end

  def test_a_failing_adapter_makes_the_hook_failing_until_a_pass_succeeds
    asked("alpha", "r-1")
    failures = {
      { "exit" => 3, "stderr" => "first line\ngh: not authenticated" } => "exit 3: gh: not authenticated",
      { "raw" => "not json" } => "not JSON: not json",
      { "raise" => "kaboom" } => "exit 1: kaboom"
    }
    failures.each do |entry, reason|
      script("forward" => entry)
      assert_equal [1, "fake  failing: #{reason}\n", ""], wf_poll(live: [%w[alpha r-1]]), entry.inspect
      assert_equal [reason, "2026-11-16T22:00:00Z"], [state.error, state.failing_since]
      @clock.sleep(10)
    end
    assert_equal({}, state.items)

    script({})
    assert_equal [0, "fake  forwarded 1\n", ""], wf_poll(live: [%w[alpha r-1]])
    assert_equal [nil, nil, "2026-11-16T22:00:30Z"], [state.error, state.failing_since, state.last_poll]
  end

  # An adapter's stderr that is not in the locale's encoding, or no UTF-8 at
  # all, is still recorded: the state file is JSON, which takes only UTF-8.
  def test_a_failing_adapters_stderr_is_utf_8_whatever_the_locale
    asked("alpha", "r-1")
    adapter = File.join(@tmp, "wf-hook-sh")
    File.write(adapter, %q(#!/bin/sh) + "\n" + %q(printf '\360\237\221\215 \377\n' >&2; exit 1) + "\n", perm: 0o755)
    hook = Wf::Hooks::Hook.new(name: "fake", adapter: adapter, whitelist: %w[octocat], settings: {})
    was = Encoding.default_external
    verbose, $VERBOSE = $VERBOSE, nil
    Encoding.default_external = Encoding::US_ASCII
    live([%w[alpha r-1]]) do
      assert_raises(Wf::Hooks::Failed) { Wf::Hooks::Pass.new(hook, env: @env, clock: @clock, key: @key).run }
    end
    assert_equal "exit 1: 👍 \uFFFD", state.error
  ensure
    Encoding.default_external = was if was
    $VERBOSE = verbose
  end

  # An error wf did not foresee is the hook failing too, recorded and raised
  # on as it is; what the pass did before it is kept.
  def test_an_unexpected_error_in_a_pass_is_recorded_and_raised
    asked("alpha", "r-1")
    boom = ArgumentError.new("first\xFF line\nsecond")
    pass = Wf::Hooks::Pass.new(hook, env: @env, clock: @clock, key: @key,
                                     call: ->(_, verb, _, **) { verb == "forward" ? { "ref" => "r", "url" => "u" } : raise(boom) })
    live([%w[alpha r-1]]) { assert_same boom, assert_raises(ArgumentError) { pass.run } }
    assert_equal ["first\uFFFD line", "2026-11-16T22:00:00Z", nil], [state.error, state.failing_since, state.last_poll]
    assert_equal ["r-1:6@alpha"], state.items.keys
  end

  # `wf hooks poll` reports it and goes on; `wf hooks` shows it.
  def test_an_unexpected_error_in_one_hook_does_not_stop_the_next
    config(%w[bad fake].map { |n| %([hooks.#{n}]\nadapter = "#{FAKE}"\nwhitelist = ["octocat"]\n) }.join)
    FileUtils.mkdir_p(File.dirname(Wf::Hooks::State.path("bad", @env)))
    File.write(Wf::Hooks::State.path("bad", @env), JSON.generate("items" => "nonsense"))
    asked("alpha", "r-1")
    code, out, err = wf_poll(live: [%w[alpha r-1]])
    assert_equal [1, ""], [code, err]
    assert_match(/\Abad   failing: undefined method .*\nfake  forwarded 1\n\z/, out)

    listed = StringIO.new
    assert_equal 1, Wf::CLI.start(%w[hooks], env: @env, out: listed, err: StringIO.new, clock: @clock)
    assert_match(/^bad .*failing since .*: undefined method /, listed.string)
  end

  # Nothing can be recorded when the state file can't be read.
  def test_a_state_file_wf_cannot_read_is_reported_and_the_next_hook_goes_on
    config(%w[bad fake].map { |n| %([hooks.#{n}]\nadapter = "#{FAKE}"\nwhitelist = ["octocat"]\n) }.join)
    FileUtils.mkdir_p(Wf::Hooks::State.path("bad", @env))
    code, out, err = wf_poll
    assert_equal [1, ""], [code, err]
    assert_match(/\Abad   failing: Is a directory.*\nfake  forwarded 0\n\z/, out)
  end

  def test_a_per_question_error_does_not_stop_the_others
    asked("alpha", "r-1")
    asked("beta", "r-2")
    pass = Wf::Hooks::Pass.new(hook, env: @env, clock: @clock, key: @key,
                                     call: lambda { |h, verb, body, **|
                                       if body.dig(:question, :project) == "alpha"
                                         raise Wf::Hooks::Refused, "no repo for alpha"
                                       end

                                       Wf::Hooks::Call.call(h, verb, body, env: @env)
                                     })
    live([%w[alpha r-1], %w[beta r-2]]) { pass.run }
    assert_equal [1, ["no repo for alpha"]], [pass.counts["forwarded"], pass.not_forwarded]
    assert_equal ["r-2:6@beta"], state.items.keys
    assert_equal({ "r-1:6@alpha" => "no repo for alpha" }, state.not_forwarded)
    assert_equal [nil, nil], [state.error, state.failing_since]
  end

  def test_a_question_the_adapter_refuses_is_not_forwarded_but_the_hook_is_not_failing
    asked("alpha", "r-1")
    asked("alpha", "r-2")
    script("forward" => { "error" => "no repo for alpha" })
    line = "fake  forwarded 0; not forwarded: no repo for alpha\n"
    assert_equal [0, line, ""], wf_poll(live: [%w[alpha r-1], %w[alpha r-2]])
    assert_equal({ "r-1:6@alpha" => "no repo for alpha", "r-2:6@alpha" => "no repo for alpha" }, state.not_forwarded)
    assert_equal ["2026-11-16T22:00:00Z", nil, nil], [state.last_poll, state.error, state.failing_since]

    # Each pass tries a refused question again; a failing hook it was is ok again.
    Wf::Hooks::State.with("fake", @env) { |s| s.failed!("exit 1: down", "2026-11-16T21:00:00Z") }
    assert_equal [0, line, ""], wf_poll(live: [%w[alpha r-1], %w[alpha r-2]])
    assert_equal 4, logged.size
    assert_nil state.error

    # Several reasons are joined; a refusal clears once its question forwards or ends.
    script({})
    append(store("alpha"), "r-2", "step.entered", { "from" => "build", "to" => "review", "trigger" => "done", "turn" => 1,
                                                     "script" => false })
    assert_equal [0, "fake  forwarded 1\n", ""], wf_poll(live: [%w[alpha r-1], %w[alpha r-2]])
    assert_equal({}, state.not_forwarded)
    assert_equal ["r-1:6@alpha"], state.items.keys
  end

  def test_several_refusals_are_joined_once_each
    adapter = File.join(@tmp, "wf-hook-picky")
    File.write(adapter, <<~RUBY)
      #!/usr/bin/env ruby
      require #{File.expand_path("../adapters/lib/wf_hook", __dir__).inspect}
      WfHook.run("forward" => lambda { |req|
        project = req.dig("question", "project")
        project == "gamma" ? { "ref" => "r", "url" => "u" } : { "error" => "no repo for \#{project}" }
      }, "poll" => ->(_) { { "signals" => [] } })
    RUBY
    File.chmod(0o755, adapter)
    config(%([hooks.picky]\nadapter = "#{adapter}"\nwhitelist = ["octocat"]\n))
    asked("alpha", "r-1")
    asked("alpha", "r-2")
    asked("beta", "r-3")
    asked("gamma", "r-4")
    runs = [%w[alpha r-1], %w[alpha r-2], %w[beta r-3], %w[gamma r-4]]
    assert_equal [0, "picky  forwarded 1; not forwarded: no repo for alpha, no repo for beta\n", ""], wf_poll(live: runs)
  end

  def test_the_call_times_out_and_kills_the_adapter
    script("forward" => { "sleep" => 30, "ref" => "late", "url" => "u" })
    question = { question: { key: "r-1:6@alpha" } }
    started = Time.now
    error = assert_raises(Wf::Hooks::Failed) { Wf::Hooks::Call.call(hook, "forward", question, env: @env, timeout: 0.5) }
    assert_equal "no result in 0.5s", error.message
    assert_operator Time.now - started, :<, 10
  end

  def test_the_call_names_a_missing_adapter_and_ignores_unknown_result_fields
    missing = Wf::Hooks::Hook.new(name: "gone", adapter: "wf-hook-nowhere", whitelist: ["x"], settings: {})
    error = assert_raises(Wf::Hooks::Failed) { Wf::Hooks::Call.call(missing, "poll", { items: [] }, env: @env) }
    assert_equal "adapter wf-hook-nowhere not found", error.message

    script("poll" => { "signals" => [], "extra" => 1 })
    assert_equal({ "signals" => [], "extra" => 1 }, Wf::Hooks::Call.call(hook, "poll", { items: [] }, env: @env))
    script("poll" => { "raw" => "[1, 2]" })
    error = assert_raises(Wf::Hooks::Failed) { Wf::Hooks::Call.call(hook, "poll", { items: [] }, env: @env) }
    assert_equal "not JSON: [1, 2]", error.message
  end
end
