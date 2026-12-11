# frozen_string_literal: true

# Runs test files side by side, each in a process of its own (a file of many
# tests, in several):
#
#   ruby -Ilib -Itest test/support/parallel.rb <file>... [-- <minitest args>]
#
# This process loads wf once and forks a child per file, so a file costs no
# Ruby boot; test_helper, with what it changes in the environment, is each
# child's own. A file's output is printed only when it fails. JOBS sets how
# many run at once (default: two per CPU, since tests mostly wait on what
# they spawn). SHARD=2/4 runs the second of four shares of the files, for CI.
require "etc"
require "tempfile"
$LOAD_PATH.unshift File.expand_path("../../lib", __dir__), File.expand_path("..", __dir__)
require "wf"
require "minitest"

class ParallelTests
  TESTS = 10 # the most tests of a file one process runs
  Unit = Struct.new(:file, :part, :parts, :size) do
    def to_s = parts == 1 ? file : "#{file} (#{part + 1} of #{parts})"
  end
  COUNTS = /^(\d+) runs, (\d+) assertions, (\d+) failures, (\d+) errors, (\d+) skips$/

  def initialize(files, args, jobs:, shard: "1/1")
    nth, of = shard.match(%r{\A(\d+)/(\d+)\z})&.captures&.map(&:to_i)
    abort "SHARD is 1/4 to 4/4, not #{shard}" unless nth&.between?(1, of)

    # The longest first: a long one started last would run on alone.
    units = files.flat_map { |f| split(f) }.sort_by { |u| [-u.size, u.file, u.part] }
    @units = units.select.with_index { |_, i| i % of == nth - 1 }
    @args = args
    @jobs = jobs
    @running = {}
    @totals = [0] * 5
    @failed = []
    @times = {}
  end

  def call
    abort "no test files" if @units.empty?

    started = now
    total = @units.map(&:file).uniq.size
    until @units.empty? && @running.empty?
      start(@units.shift) while @units.any? && @running.size < @jobs
      finish(*Process.wait2)
    end
    report(total, now - started)
    @failed.empty? && @totals.first.positive?
  end

  private

  # A part's share of the file's bytes stands for how long it takes.
  def split(file)
    parts = [(File.binread(file).scan(/^\s*def test_/).size / TESTS.to_f).ceil, 1].max
    Array.new(parts) { |part| Unit.new(file, part, parts, File.size(file) / parts) }
  end

  def start(unit)
    log = Tempfile.new("wf-test")
    pid = fork do
      $stdout.reopen(log.path, "w")
      $stderr.reopen($stdout)
      $stdout.sync = true
      $stdin.reopen(File::NULL)
      $PROGRAM_NAME = unit.file
      ARGV.replace(@args)
      take(unit) if unit.parts > 1
      load File.expand_path(unit.file)
    end
    @running[pid] = [unit, log, now]
  end

  # In a child: only the unit's share of each class's tests. Sorted before it
  # is taken, as minitest shuffles them by a seed no two children share.
  def take(unit)
    Minitest::Test.singleton_class.prepend(Module.new do
      define_method(:runnable_methods) do
        mine = super().sort.select.with_index { |_, i| i % unit.parts == unit.part }
        mine.shuffle(random: Random.new(Minitest.seed || 0))
      end
    end)
  end

  def finish(pid, status)
    unit, log, started = @running.delete(pid)
    @times[unit] = now - started
    out = File.read(log.path, encoding: "UTF-8").scrub
    log.close!
    # No counts: the file died, or exited, before its tests were done.
    counts = out.scan(COUNTS).last
    counts&.each_with_index { |n, i| @totals[i] += n.to_i }
    return if counts && (status.success? || out.include?("\nNothing ran for filter: "))

    @failed << unit.to_s
    puts "== #{unit} (#{status})", out
  end

  def report(total, seconds)
    puts "Slowest: #{@times.max_by(5) { |_, t| t }.map { |f, t| format("%s %.1fs", File.basename(f.to_s), t) }.join(", ")}"
    puts format("%d runs, %d assertions, %d failures, %d errors, %d skips (%d files in %.1fs, %d at once)",
                *@totals, total, seconds, @jobs)
    @failed.sort.each { |f| puts "FAILED: #{f}" }
  end

  def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
end

if $PROGRAM_NAME == __FILE__
  at = ARGV.index("--") || ARGV.size
  jobs = Integer(ENV.fetch("JOBS") { Etc.nprocessors * 2 })
  exit ParallelTests.new(ARGV[0...at], ARGV[(at + 1)..] || [], jobs: jobs, shard: ENV.fetch("SHARD", "1/1")).call
end
