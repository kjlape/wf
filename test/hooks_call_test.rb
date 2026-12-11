# frozen_string_literal: true

require "test_helper"

# One adapter call (Hooks::Call, PROTOCOL.md "Results and failures") has one
# deadline: writing the request, waiting and reading the output. Past it the
# adapter's process group is ended, so nothing blocks on it while the pass
# holds the hook's lock.
class HooksCallTest < Minitest::Test
  include WfTestHelpers

  def setup = @tmp = File.realpath(Dir.mktmpdir("wf-hooks-call"))
  def teardown = FileUtils.rm_rf(@tmp)

  def call(script, body = {}, timeout: 0.5, **more)
    adapter = File.join(@tmp, "wf-hook-sh")
    File.write(adapter, "#!/bin/sh\ncd '#{@tmp}'\n#{script}\n", perm: 0o755)
    hook = Wf::Hooks::Hook.new(name: "sh", adapter: adapter, whitelist: %w[octocat], settings: {})
    Wf::Hooks::Call.call(hook, "poll", body, env: { "PATH" => ENV.fetch("PATH") }, timeout: timeout, **more)
  end

  # The call's error, which must not take long after its deadline.
  def timed_out(...)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    error = assert_raises(Wf::Hooks::TimedOut) { call(...) }
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 6
    assert_equal "no result in 0.5s", error.message
  end

  # The process whose pid the script wrote is gone, or dead and not reaped.
  def assert_ended(file)
    pid = File.read(File.join(@tmp, file)).to_i
    assert_operator pid, :>, 0
    50.times do
      state = `ps -o stat= -p #{pid}`.strip
      return if state.empty? || state.start_with?("Z")

      sleep 0.02
    end
    flunk "process #{pid} is still running"
  end

  def test_a_child_left_holding_stdout_does_not_outlast_the_deadline
    timed_out("cat >/dev/null; sleep 20 & echo $! >pid; echo '{}'")
    assert_ended("pid")
  end

  def test_a_child_that_ignores_term_is_killed
    grace = Wf::Hooks::Call.send(:remove_const, :KILL_GRACE)
    Wf::Hooks::Call.const_set(:KILL_GRACE, 0.2)
    timed_out("cat >/dev/null; (trap '' TERM; echo >ready; sleep 20) & echo $! >pid; while [ ! -e ready ]; do sleep 0.01; done; echo '{}'")
    assert_ended("pid")
  ensure
    Wf::Hooks::Call.send(:remove_const, :KILL_GRACE)
    Wf::Hooks::Call.const_set(:KILL_GRACE, grace)
  end

  # Over 64 KB, a pipe's buffer: the write blocks until the adapter reads.
  def test_an_adapter_that_does_not_read_a_large_request_does_not_outlast_the_deadline
    timed_out("echo $$ >pid; exec sleep 20", { items: ["x" * 300_000] })
    assert_ended("pid")
  end

  def test_a_large_request_and_a_large_result_go_through
    result = call(%q(cat >request; printf '{"signals":"'; head -c 300000 /dev/zero | tr '\0' x; printf '"}'),
                  { items: ["x" * 300_000] }, timeout: 20)
    assert_equal 300_000, result["signals"].size
    assert_operator File.size(File.join(@tmp, "request")), :>, 300_000
  end

  def test_an_adapter_that_answers_without_reading_its_request_is_heard
    assert_equal({ "ok" => 1 }, call(%(echo '{"ok":1}'), { items: ["x" * 300_000] }, timeout: 20))
  end

  # What a failed forward left on the service, if the adapter says.
  def test_a_failure_may_come_with_the_item_it_left
    { %(echo '{"error":"HTTP 502","ref":"x#12","url":"u"}'; exit 1) => ["x#12", "u"],
      %(echo '{"error":"HTTP 502","ref":"x#12"}') => ["x#12", nil],
      %(echo '{"error":"HTTP 502"}') => [nil, nil], "exit 1" => [nil, nil], "echo oops; exit 1" => [nil, nil],
      %(echo '{"error":"HTTP 502","ref":12,"url":3}') => [nil, nil], %(echo '{"error":"x","ref":""}') => [nil, nil] }.each do |script, made|
      error = assert_raises(Wf::Hooks::Failed) { call("cat >/dev/null; #{script}", timeout: 20) }
      assert_equal made, [error.ref, error.url], script
    end
  end

  # The daemon's stop kills the thread that calls.
  def test_killing_the_calling_thread_ends_the_adapter_and_its_children
    thread = Thread.new { call("sleep 20 & echo $! >pid.tmp; mv pid.tmp pid; wait", timeout: 20) }
    500.times { File.exist?(File.join(@tmp, "pid")) ? break : sleep(0.01) }
    thread.kill
    assert thread.join(5), "the thread ended"
    assert_ended("pid")
  end

  def test_a_call_at_protocol_2_says_so
    echo = "printf '{\"got\":'; cat; echo '}'"
    assert_equal 1, call(echo, timeout: 20).dig("got", "protocol")
    assert_equal 2, call(echo, timeout: 20, protocol: 2).dig("got", "protocol")
  end

  def test_an_adapter_of_version_1_refuses_a_call_at_2
    hook = Wf::Hooks::Hook.new(name: "fake", adapter: File.expand_path("fixtures/wf-hook-fake-v1", __dir__), whitelist: %w[octocat], settings: {})
    call = ->(**at) { Wf::Hooks::Call.call(hook, "poll", { items: [] }, env: ENV.to_h, **at) }
    assert_equal({ "signals" => [] }, call.call)
    error = assert_raises(Wf::Hooks::Refused) { call.call(protocol: 2) }
    assert_equal "unknown protocol 2 (this adapter speaks 1)", error.message
  end
end
