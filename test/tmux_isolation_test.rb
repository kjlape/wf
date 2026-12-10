# frozen_string_literal: true

require "test_helper"
require "open3"
require "rbconfig"

# No test, and nothing a test spawns, can reach the developer's tmux server:
# the suite runs without TMUX and TMUX_PANE, with TMUX_TMPDIR at a directory
# of its own, and the `tmux` on its PATH keeps it there whatever env a child
# is given (test/support/no_tmux.rb).
class TmuxIsolationTest < Minitest::Test
  # A developer's $TMUX, as a test's env could carry it into a child.
  OUTSIDE = { "TMUX" => "/nonexistent/default,1,0", "TMUX_PANE" => "%99" }.freeze

  def dir = WfTestNoTmux.dir

  def setup
    skip "tmux is not installed" unless WfTestNoTmux.real_tmux
  end

  # list-sessions only reads; its error names the socket it tried.
  def socket_tried(env = {}, **opts)
    _out, err, st = Open3.capture3(env, "tmux", "list-sessions", **opts)
    refute st.success?, "a tmux server answered: #{err}"
    err
  end

  def test_the_suite_runs_outside_tmux_with_its_own_tmux_tmpdir
    assert_nil ENV.fetch("TMUX", nil)
    assert_nil ENV.fetch("TMUX_PANE", nil)
    assert_equal dir, ENV.fetch("TMUX_TMPDIR")
    assert File.directory?(dir), dir
    assert File.realpath(dir).start_with?(File.realpath(Dir.tmpdir)), dir
  end

  def test_a_plain_tmux_names_a_socket_under_the_suites_dir
    assert_includes socket_tried, "#{dir}/tmux-#{Process.uid}/default"
  end

  def test_a_tmux_given_the_developers_tmux_still_stays_in_the_suites_dir
    assert_includes socket_tried(OUTSIDE), "#{dir}/tmux-#{Process.uid}/default"
  end

  def test_a_tmux_given_another_tmux_tmpdir_stays_in_the_suites_dir
    Dir.mktmpdir do |other|
      assert_includes socket_tried(OUTSIDE.merge("TMUX_TMPDIR" => other)), "#{dir}/tmux-#{Process.uid}/default"
    end
  end

  def test_a_tmux_spawned_with_only_path_stays_in_the_suites_dir
    err = socket_tried(OUTSIDE.merge("PATH" => ENV.fetch("PATH")), unsetenv_others: true)
    assert_includes err, "#{dir}/tmux-#{Process.uid}/default"
  end

  # Host mode: a TMUX that names a socket under the suite's dir is kept.
  def test_a_tmux_inside_a_server_of_the_suites_keeps_its_tmux
    sock = "#{dir}/tmux-#{Process.uid}/wf-test-host"
    assert_includes socket_tried({ "TMUX" => "#{sock},1,0", "TMUX_PANE" => "%1" }), sock
  end

  # The fixtures the tests spawn (often with a cut-down env) leave tmux the
  # same way: no TMUX, and a TMUX_TMPDIR that is a real directory (tmux
  # falls back to /tmp when it is not).
  def test_a_fixture_drops_tmux_and_keeps_an_existing_tmux_tmpdir
    lib = File.expand_path("support/no_tmux", __dir__)
    code = 'WfTestNoTmux.child!; print [ENV["TMUX"].inspect, ENV["TMUX_PANE"].inspect, ' \
           'File.directory?(ENV.fetch("TMUX_TMPDIR"))].join(" ")'
    out, err, st = Open3.capture3(OUTSIDE.merge("PATH" => ENV.fetch("PATH")), RbConfig.ruby, "-r", lib, "-e", code,
                                  unsetenv_others: true)
    assert st.success?, err
    assert_equal "nil nil true", out
    %w[wf-daemon-child wf-terminal-run].each do |f|
      assert_includes File.read(File.expand_path("fixtures/#{f}", __dir__)), "WfTestNoTmux.child!", f
    end
  end
end
