# frozen_string_literal: true

require "test_helper"

# Wf::Muxes, the one registry every multiplexer adapter is built from
# (cycle multiplexers 01).
class MuxesTest < Minitest::Test
  include WfTestHelpers

  # A kind registered only for a test.
  class Probe < Wf::Adapter
    attr_reader :env, :invocation_dir, :socket

    def initialize(env:, invocation_dir:, socket: nil)
      super()
      @env = env
      @invocation_dir = invocation_dir
      @socket = socket
    end
  end

  def teardown
    Wf::Muxes::KINDS.delete(:probe)
    Wf::Muxes::KINDS.delete(:later)
  end

  # A kind the DSL accepts but no adapter is registered for yet.
  def test_a_known_kind_without_an_adapter_is_not_built_yet
    Wf::Muxes::KINDS[:later] = nil
    e = assert_raises(Wf::Adapter::Error) { Wf::Muxes.build(:later, env: {}, invocation_dir: Dir.pwd) }
    assert_equal "wf: mux :later is not built yet (known: :herdr, :tmux)", e.message
  end

  def test_build_tmux_is_a_tmux_adapter_on_the_workflows_socket
    a = Wf::Muxes.build(:tmux, env: {}, invocation_dir: Dir.pwd, options: { socket: "work" })
    assert_instance_of Wf::Adapters::Tmux, a
    assert_equal "work", a.instance_variable_get(:@socket)
  end

  def test_build_herdr_is_a_herdr_adapter
    assert_instance_of Wf::Adapters::Herdr, Wf::Muxes.build(:herdr, env: {}, invocation_dir: Dir.pwd)
  end

  def test_an_unknown_kind_is_not_built_yet_and_names_the_known_kinds
    e = assert_raises(Wf::Adapter::Error) { Wf::Muxes.build(:nope, env: {}, invocation_dir: Dir.pwd) }
    assert_equal "wf: mux :nope is not built yet (known: :herdr, :tmux)", e.message
  end

  def test_a_kind_registered_in_one_place_is_what_the_cli_builds
    Wf::Muxes::KINDS[:probe] = Probe
    mux = Wf::Mux.new(kind: :probe, options: { socket: "work" }, location: "workflow.rb:1")
    cli = Wf::CLI.new(env: { "X" => "1" }, cwd: "/somewhere")
    a = cli.send(:adapter_for, mux)
    assert_instance_of Probe, a
    assert_equal [{ "X" => "1" }, "/somewhere", "work"], [a.env, a.invocation_dir, a.socket]
  end

  def test_the_cli_names_the_workflow_line_for_a_kind_not_built_yet
    Wf::Muxes::KINDS[:later] = nil
    mux = Wf::Mux.new(kind: :later, options: {}, location: "workflow.rb:3")
    e = assert_raises(Wf::Adapter::Error) { Wf::CLI.new.send(:adapter_for, mux) }
    assert_equal "wf: workflow.rb:3: mux :later is not built yet (known: :herdr, :tmux)", e.message
  end

  def test_the_dsls_kinds_are_the_registrys
    assert_equal Wf::DSL::TopLevel::MUX_KINDS.sort, Wf::Muxes::KINDS.keys.sort
  end

  def test_of_run_reads_the_bound_sources_mux_without_evaluating_it
    with_store(%(raise "evaluated"\nmux :tmux, socket: "work"\nworkflow(:fix) {}\n)) do |store, run|
      assert_equal({ kind: :tmux, socket: "work" }, Wf::Muxes.of_run(store, run))
    end
    with_store(%(mux :tmux\n)) do |store, run|
      assert_equal({ kind: :tmux, socket: nil }, Wf::Muxes.of_run(store, run))
    end
  end

  def test_of_run_is_herdr_without_a_mux_call_or_a_readable_log
    with_store(HELLO) do |store, run|
      assert_equal({ kind: :herdr, socket: nil }, Wf::Muxes.of_run(store, run))
      assert_equal({ kind: :herdr, socket: nil }, Wf::Muxes.of_run(store, "r-none"))
    end
  end

  # Cycle multiplexers 02: the run's own record wins over its source.
  def test_of_run_prefers_the_mux_recorded_on_workflow_bound
    with_store(%(mux :tmux, socket: "work"\n), mux: { "kind" => "tmux", "socket" => "other" }) do |store, run|
      assert_equal({ kind: :tmux, socket: "other" }, Wf::Muxes.of_run(store, run))
    end
    with_store(%(mux :tmux\n), mux: { "kind" => "herdr" }) do |store, run|
      assert_equal({ kind: :herdr, socket: nil }, Wf::Muxes.of_run(store, run))
    end
  end

  def test_of_run_reads_the_old_fixture_log_as_herdr
    store = Wf::Store.new(OLD_HERDR_LOG, clock: Wf::Clock.new)
    assert_equal({ kind: :herdr, socket: nil }, Wf::Muxes.of_run(store, "r-old-done"))
  end

  private

  def with_store(source, mux: nil)
    Dir.mktmpdir do |dir|
      store = Wf::Store.new(dir, clock: Wf::Clock.new)
      digest = store.put_blob(source)
      store.append("r-1", type: "workflow.bound", author: "runner", payload: { "workflow" => "fix", "digest" => digest, "mux" => mux }.compact)
      yield store, "r-1"
    end
  end
end
