# frozen_string_literal: true

require "test_helper"

# Inbox hooks 02: a hook's state file (P4), $XDG_STATE_HOME/wf/hooks/<name>.json,
# read and written under an flock on <name>.lock so the daemon's thread and a
# manual `wf hooks poll` never interleave.
class HooksStateTest < Minitest::Test
  include WfTestHelpers

  def with_env
    with_tmp { |dir| yield({ "XDG_STATE_HOME" => File.join(dir, "state"), "HOME" => dir }, dir) }
  end

  def path(dir, name = "github") = File.join(dir, "state", "wf", "hooks", "#{name}.json")

  def test_a_missing_file_reads_empty
    with_env do |env, dir|
      Wf::Hooks::State.with("github", env) do |state|
        assert_equal({}, state.items)
        assert_nil state.last_poll
        assert_nil state.error
        assert_nil state.failing_since
      end
      assert_equal({}, Wf::Hooks::State.read("github", env).items)
      assert_equal %w[github.json github.lock], Dir.children(File.dirname(path(dir))).sort
    end
  end

  def test_the_file_is_written_whole_on_block_exit
    with_env do |env, dir|
      Wf::Hooks::State.with("github", env) do |state|
        state.forwarded!("r-1:6@alpha", root: "/roots/alpha", ref: "example/inbox#12",
                                        url: "https://example.invalid/12", at: "2026-12-10T10:00:00Z")
        state.failed!("boom", "2026-12-10T10:00:00Z")
        refute File.exist?(path(dir)), "nothing written before the block ends"
      end
      data = JSON.parse(File.read(path(dir)))
      assert_equal({ "r-1:6@alpha" => { "root" => "/roots/alpha", "ref" => "example/inbox#12",
                                        "url" => "https://example.invalid/12", "forwarded_at" => "2026-12-10T10:00:00Z" } },
                   data["items"])
      assert_equal ["boom", "2026-12-10T10:00:00Z", nil], data.values_at("error", "failing_since", "last_poll")
      assert_equal %w[github.json github.lock], Dir.children(File.dirname(path(dir))).sort, "no temp file left"

      # A raised block writes nothing.
      assert_raises(RuntimeError) do
        Wf::Hooks::State.with("github", env) do |state|
          state.ok!
          raise "mid-pass"
        end
      end
      assert_equal "boom", JSON.parse(File.read(path(dir)))["error"]
    end
  end

  def test_failing_since_is_kept_from_the_first_failure_and_ok_clears_it
    with_env do |env, _|
      Wf::Hooks::State.with("github", env) { |s| s.failed!("one", "2026-12-10T10:00:00Z") }
      Wf::Hooks::State.with("github", env) { |s| s.failed!("two", "2026-12-10T10:01:00Z") }
      state = Wf::Hooks::State.read("github", env)
      assert_equal ["two", "2026-12-10T10:00:00Z"], [state.error, state.failing_since]

      Wf::Hooks::State.with("github", env) do |s|
        s.polled!("2026-12-10T10:02:00Z")
        s.ok!
      end
      state = Wf::Hooks::State.read("github", env)
      assert_equal [nil, nil, "2026-12-10T10:02:00Z"], [state.error, state.failing_since, state.last_poll]
    end
  end

  def test_concurrent_blocks_serialize
    with_env do |env, _|
      threads = 2.times.map do
        Thread.new do
          Wf::Hooks::State.with("github", env) do |state|
            n = state.items.size
            sleep 0.1
            state.forwarded!("r-#{n}:1@alpha", root: "/r", ref: "x", url: "u", at: "t")
          end
        end
      end
      threads.each(&:join)
      assert_equal %w[r-0:1@alpha r-1:1@alpha], Wf::Hooks::State.read("github", env).items.keys.sort
    end
  end
end
