# frozen_string_literal: true

require "test_helper"
require "open3"
require "json"
require_relative "../adapters/lib/wf_hook"

# Inbox hooks 01: adapters/lib/wf_hook.rb, the helper every adapter shares,
# through the fake adapter (test/fixtures/wf-hook-fake) run as a process, as
# wf will run a real one: one JSON object in, one JSON line out.
class WfHookHelperTest < Minitest::Test
  include WfTestHelpers

  FAKE = File.expand_path("fixtures/wf-hook-fake", __dir__)
  FAKE_V1 = "#{FAKE}-v1"

  REQUEST = {
    "protocol" => 1, "verb" => "forward", "hook" => { "name" => "github", "settings" => {} },
    "question" => { "key" => "r-1:7@acme/storefront", "project" => "acme/storefront", "run" => "r-1", "seq" => 7,
                    "workflow" => "fix", "step" => "build", "role" => "dev", "text" => "Tabs or spaces?",
                    "options" => [{ "label" => "Spaces", "description" => nil }], "asked_at" => "2026-12-10T10:00:00Z" }
  }.freeze

  def with_fake(script = nil)
    with_tmp do |dir|
      env = { "WF_HOOK_FAKE_LOG" => File.join(dir, "log.jsonl"), "WF_HOOK_FAKE_SCRIPT" => File.join(dir, "script.json") }
      File.write(env["WF_HOOK_FAKE_SCRIPT"], JSON.generate(script)) if script
      yield env, dir
    end
  end

  # [status, stdout, stderr] for one request.
  def call(env, request, fake: FAKE)
    out, err, st = Open3.capture3(env, fake, stdin_data: request.is_a?(String) ? request : JSON.generate(request))
    [st.exitstatus, out, err]
  end

  def logged(env) = File.exist?(env["WF_HOOK_FAKE_LOG"]) ? File.readlines(env["WF_HOOK_FAKE_LOG"]).map { |l| JSON.parse(l) } : []

  def test_a_known_verb_answers_from_the_script_and_is_logged
    with_fake("forward" => { "ref" => "example/inbox#12", "url" => "https://example.invalid/12" }) do |env, _|
      status, out, err = call(env, REQUEST)
      assert_equal [0, ""], [status, err]
      assert_equal %({"ref":"example/inbox#12","url":"https://example.invalid/12"}\n), out
      assert_equal [REQUEST], logged(env)
    end
  end

  def test_unscripted_verbs_answer_harmlessly
    with_fake do |env, _|
      assert_equal [0, %({"ref":"fake:r-1:7@acme/storefront","url":"https://example.invalid/fake/r-1:7@acme/storefront"}\n), ""],
                   call(env, REQUEST)
      poll = { "protocol" => 1, "verb" => "poll", "hook" => REQUEST["hook"], "items" => [] }
      assert_equal [0, %({"signals":[]}\n), ""], call(env, poll)
      close = { "protocol" => 1, "verb" => "close", "hook" => REQUEST["hook"],
                "item" => { "key" => "k", "ref" => "r" }, "outcome" => { "kind" => "run_ended", "text" => "Closed." } }
      assert_equal [0, "{}\n", ""], call(env, close)
      assert_equal %w[forward poll close], logged(env).map { |r| r["verb"] }
    end
  end

  def test_a_scripted_error_and_exit_and_raw_output
    with_fake("forward" => { "error" => "no repo for acme/storefront" },
              "poll" => { "exit" => 3, "stderr" => "fizzy: not authenticated" },
              "close" => { "raw" => "not json" }) do |env, _|
      assert_equal [0, %({"error":"no repo for acme/storefront"}\n), ""], call(env, REQUEST)
      assert_equal [3, "", "fizzy: not authenticated\n"], call(env, REQUEST.merge("verb" => "poll"))
      assert_equal [0, "not json", ""], call(env, REQUEST.merge("verb" => "close"))
    end
  end

  def test_an_unknown_verb_or_protocol_answers_error
    with_fake do |env, _|
      status, out, = call(env, REQUEST.merge("verb" => "dismiss"))
      assert_equal 0, status
      assert_equal({ "error" => %(unknown verb "dismiss" (this adapter knows forward, poll, close)) }, JSON.parse(out))

      status, out, = call(env, REQUEST.merge("protocol" => 3))
      assert_equal 0, status
      assert_equal({ "error" => "unknown protocol 3 (this adapter speaks 1, 2)" }, JSON.parse(out))
      assert_equal [], logged(env), "refused before the handler"
    end
  end

  # Trust and step hooks 02: version 2, for an adapter that says it speaks it.
  ITEM = { "protocol" => 2, "verb" => "forward", "hook" => REQUEST["hook"],
           "item" => { "kind" => "step", "key" => "r-1:8@acme/storefront", "project" => "acme/storefront",
                       "title" => "Ship it?", "body" => [{ "text" => "Ship it?" }], "choices" => [{ "label" => "approve" }] } }.freeze
  ADD = { "protocol" => 2, "verb" => "add", "hook" => REQUEST["hook"],
          "item" => { "key" => "trust-1@acme/storefront", "ref" => "r" }, "add" => { "id" => "w-2", "body" => [] } }.freeze

  def test_an_adapter_speaks_version_1_unless_it_says_so
    with_fake do |env, _|
      refusal = %({"error":"unknown protocol 2 (this adapter speaks 1)"}\n)
      assert_equal [0, refusal, ""], call(env, ITEM, fake: FAKE_V1)
      assert_equal [], logged(env), "refused before the handler"
      assert_equal 0, call(env, REQUEST, fake: FAKE_V1).first

      ref = "r-1:8@acme/storefront"
      assert_equal [0, %({"ref":"fake:#{ref}","url":"https://example.invalid/fake/#{ref}"}\n), ""], call(env, ITEM)
      assert_equal [REQUEST, ITEM], logged(env)
    end
  end

  # Adapters pass their handlers without braces, which a method that takes
  # keywords reads as keywords.
  def test_run_takes_its_handlers_with_braces_or_without
    helper = File.expand_path("../adapters/lib/wf_hook.rb", __dir__)
    ['"poll" => ->(_) { {} }', '{ "poll" => ->(_) { {} } }', '"poll" => ->(_) { {} }, protocols: [1]'].each do |args|
      out, err, = Open3.capture3(RbConfig.ruby, "-r", helper, "-e", "WfHook.run(#{args})",
                                 stdin_data: JSON.generate(REQUEST.merge("verb" => "poll")))
      assert_equal ["{}\n", ""], [out, err], args
    end
  end

  def test_add_is_a_verb_only_at_version_2
    with_fake do |env, _|
      assert_equal [0, %({"posts":{}}\n), ""], call(env, ADD)
      assert_equal [ADD], logged(env)
      _, out, = call(env, ADD.merge("protocol" => 1))
      assert_equal({ "error" => %(unknown verb "add" (this adapter knows forward, poll, close)) }, JSON.parse(out))
      _, out, = call(env, ADD.merge("verb" => "dismiss"))
      assert_equal({ "error" => %(unknown verb "dismiss" (this adapter knows forward, poll, close, add)) }, JSON.parse(out))
    end
  end

  def test_a_raising_handler_exits_1_with_error
    with_fake("forward" => { "raise" => "gh: HTTP 502" }) do |env, _|
      status, out, err = call(env, REQUEST)
      assert_equal 1, status
      assert_equal %({"error":"gh: HTTP 502"}\n), out
      assert_equal "gh: HTTP 502\n", err.lines.last
    end
  end

  def test_input_that_is_not_a_json_object_exits_1
    with_fake do |env, _|
      status, out, = call(env, "nope")
      assert_equal 1, status
      assert_match(/\A\{"error":"request is not JSON: /, out)
      assert_equal [1, %({"error":"request is not a JSON object"}\n)], call(env, "[1]").take(2)
    end
  end

  def test_a_handler_that_returns_no_object_exits_1
    out = StringIO.new
    err = StringIO.new
    status = WfHook.call({ "poll" => ->(_req) { [] } }, StringIO.new(JSON.generate(REQUEST.merge("verb" => "poll"))), out, err)
    assert_equal 1, status
    assert_equal %({"error":"poll returned Array, not a JSON object"}\n), out.string
  end

  # Bytes that are no UTF-8 at all are still answered as JSON.
  def test_sh_and_errors_are_utf_8_whatever_the_bytes_and_the_locale
    was = Encoding.default_external
    verbose, $VERBOSE = $VERBOSE, nil
    Encoding.default_external = Encoding::US_ASCII
    assert_equal "👍\n", WfHook.sh("printf", "👍\\n")
    err = assert_raises(WfHook::Error) { WfHook.sh("sh", "-c", %q(printf '👍 \\377\\n' >&2; exit 4)) }
    assert_equal "sh: exit 4: 👍 \uFFFD", err.message

    out = StringIO.new
    status = WfHook.call({ "poll" => ->(_req) { raise "a\xFFb" } }, StringIO.new(JSON.generate(REQUEST.merge("verb" => "poll"))), out, StringIO.new)
    assert_equal [1, %({"error":"a\uFFFDb"}\n)], [status, out.string]
  ensure
    Encoding.default_external = was if was
    $VERBOSE = verbose
  end

  def test_sh_returns_stdout_or_raises_with_stderr
    assert_equal "hi\n", WfHook.sh("echo", "hi")
    assert_equal "piped", WfHook.sh("cat", input: "piped")
    err = assert_raises(WfHook::Error) { WfHook.sh("sh", "-c", "echo partial; echo first >&2; echo 'gh: not found' >&2; exit 4") }
    assert_equal "sh: exit 4: gh: not found", err.message
    err = assert_raises(WfHook::Error) { WfHook.sh("sh", "-c", "exit 2") }
    assert_equal "sh: exit 2", err.message
    err = assert_raises(WfHook::Error) { WfHook.sh("wf-no-such-command-anywhere") }
    assert_equal "wf-no-such-command-anywhere: not found", err.message
  end
end
