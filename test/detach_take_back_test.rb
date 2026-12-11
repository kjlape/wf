# frozen_string_literal: true

require "test_helper"

# The runner that takes back a run the daemon could not take (cycle detach
# 06) goes on with what this process already had, so what would stop a fresh
# wf resume does not cost it the run.
class DetachTakeBackTest < Minitest::Test
  include WfTestHelpers

  SOURCE = <<~RUBY
    agent :dev, launch: "claude"
    script :check, run: "true"

    workflow :fix do
      step :check, by: :check
    end
  RUBY

  # Asks to detach until it is cleared.
  class Asked
    def request = @cleared ? nil : { by: "owner", via: "command" }
    def clear! = @cleared = true
    def hold_interrupts = nil
    def free_interrupts = nil
    def interrupts_settled = nil
    def interrupted? = false
    def holding_interrupts? = false
  end

  def runner(tmp, store, check, adapter, env: {})
    definition = Wf::DSL.load(SOURCE, path: "workflow.rb", digest: Wf::Loader.digest(SOURCE))
    Wf::Runner.new(store: store, definition: definition, workflow: definition.workflow("fix"), adapter: adapter,
                   clock: Wf::FakeClock.new, invocation_dir: tmp, wf_bin_dir: tmp, env: { "XDG_STATE_HOME" => tmp, **env },
                   log: @log = StringIO.new, detach_check: check)
  end

  # runs: a run detached at its first boundary, which no daemon takes, with
  # the mux gone by then. Yields the store, the first runner and the next.
  def taken_back
    with_tmp do |tmp|
      store = Wf::Store.new(File.join(tmp, ".wf"), clock: Wf::FakeClock.new)
      check = Asked.new
      adapter = Wf::Adapters::Fake.new({}, clock: Wf::FakeClock.new, post: ->(*) { 0 })
      first = runner(tmp, store, check, adapter)
      store.hold_run("r-1") { first.start("go", run: "r-1") }
      assert first.detached?
      assert_equal "the daemon is not running", first.hand_over
      def adapter.bind! = raise(Wf::Adapter::Error, "herdr: no server is running")
      yield store, first, runner(tmp, store, check, adapter)
    end
  end

  def test_a_mux_that_is_down_does_not_lose_the_run
    taken_back do |store, first, again|
      rc = store.hold_run("r-1") { again.resume(run: "r-1", kept: "the daemon is not running", after: first) }
      assert_equal [0, "run.ended"], [rc, store.events("r-1").last["type"]]
      assert_includes @log.string, "wf: warning: herdr: no server is running\n"
    end
  end

  def test_a_wf_resume_still_needs_the_mux
    taken_back do |store, _, again|
      assert_raises(Wf::Adapter::Error) { store.hold_run("r-1") { again.resume(run: "r-1") } }
      assert_equal "run.detached", store.events("r-1").last["type"]
    end
  end

  # The daemon's own TMUX_TMPDIR is not the terminal's: without this its
  # child would look for the agent's window on another tmux server.
  def test_the_handover_says_where_the_terminals_tmux_server_is_even_at_its_default
    { {} => "", { "TMUX_TMPDIR" => "/run/t" } => "/run/t" }.each do |env, sent|
      asked = nil
      request = Wf::Daemon::Client.method(:request)
      Wf::Daemon::Client.define_singleton_method(:request) { |_env, req, **| (asked = req) && { "ok" => true } }
      with_tmp do |tmp|
        store = Wf::Store.new(File.join(tmp, ".wf"), clock: Wf::FakeClock.new)
        r = runner(tmp, store, Asked.new, Wf::Adapters::Fake.new({}, clock: Wf::FakeClock.new, post: ->(*) { 0 }), env: env)
        store.hold_run("r-1") { r.start("go", run: "r-1") }
        assert_nil r.hand_over
      end
      assert_equal sent, asked["env"]["TMUX_TMPDIR"]
    ensure
      Wf::Daemon::Client.define_singleton_method(:request, request)
    end
  end
end
