# frozen_string_literal: true

require "test_helper"
require "open3"
require "rbconfig"

# test/support/parallel.rb, what rake test runs the suite with: each file in
# a process of its own, and any file that does not pass fails the whole run.
class ParallelTestsTest < Minitest::Test
  include WfTestHelpers

  RUNNER = File.expand_path("support/parallel.rb", __dir__)

  def run_files(*args, shard: nil, **files)
    with_tmp do |dir|
      paths = files.map { |name, body| File.join(dir, "#{name}_test.rb").tap { |f| File.write(f, body) } }
      out, st = Open3.capture2e({ "SHARD" => shard }, RbConfig.ruby, "-I", __dir__, RUNNER, *paths, "--", *args)
      return [out, st]
    end
  end

  def source(name, body) = <<~RUBY
    require "minitest/autorun"
    class #{name} < Minitest::Test
      def test_it = #{body}
    end
  RUBY

  def test_passing_files_pass_with_one_total
    out, st = run_files(a: source("A", "assert(true)"), b: source("B", "2.times { assert true }"))
    assert st.success?, out
    assert_match(/^2 runs, 3 assertions, 0 failures, 0 errors, 0 skips \(2 files/, out)
  end

  def test_a_failing_file_fails_the_run_and_is_shown
    out, st = run_files(a: source("A", "assert(true)"), b: source("B", 'flunk("broken here")'))
    refute st.success?
    assert_match(/broken here/, out)
    assert_match(/^2 runs, 2 assertions, 1 failures/, out)
    assert_match(/^FAILED: .*b_test\.rb/, out)
  end

  # A file that cannot load, is killed, or exits 0 without running its tests.
  def test_a_file_that_never_reports_fails_the_run
    ["raise 'no load'", "Process.kill(:KILL, $$)", "exit!(0)"].each do |body|
      out, st = run_files(a: source("A", "assert(true)"), b: body)
      refute st.success?, body
      assert_match(/^FAILED: .*b_test\.rb/, out, body)
    end
  end

  # A filter matches in some files; minitest exits 1 in the others.
  def test_arguments_after_the_dashes_go_to_minitest
    files = { a: source("A", "flunk"), b: source("B", "assert(true)") }
    out, st = run_files("-n", "/B#/", **files)
    assert st.success?, out
    assert_match(/^1 runs/, out)
    _out, st = run_files("-n", "/nothing/", **files)
    refute st.success?
  end

  def test_no_files_is_a_failure
    _out, st = run_files
    refute st.success?
  end

  # A file of many tests is split over several processes: each test runs
  # once, whatever order each process's seed puts them in.
  def test_a_long_files_tests_are_shared_out_and_each_runs_once
    tests = (1..25).map { |n| "def test_#{n} = puts('ran #{n}.') || flunk" }
    body = "require 'minitest/autorun'\nclass L < Minitest::Test\n#{tests.join("\n")}\nend\n"
    out, st = run_files(l: body)
    refute st.success?
    assert_equal (1..25).to_a, out.scan(/ran (\d+)\./).flatten.map(&:to_i).sort
    assert_match(/^25 runs, .* 25 failures.*\(1 files/, out)
    assert_equal 3, out.scan(/^FAILED: .*l_test\.rb \(\d of 3\)$/).size, out
  end

  # A CI job's share: every file is in exactly one shard.
  def test_shards_share_the_files_out
    files = %i[a b c d e].to_h { |n| [n, source(n.to_s.upcase, "puts('ran #{n}') || flunk")] }
    ran = (1..2).map { |i| run_files(shard: "#{i}/2", **files).first.scan(/ran (\w)/).flatten }
    assert(ran.none?(&:empty?))
    assert_equal %w[a b c d e], ran.flatten.sort
  end

  def test_a_shard_that_is_not_one_is_refused
    ["0/2", "3/2", "x"].each do |shard|
      _out, st = run_files(shard: shard, a: source("A", "assert(true)"))
      refute st.success?, shard
    end
  end
end
