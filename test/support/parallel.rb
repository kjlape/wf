# frozen_string_literal: true

# Runs test files side by side, each in a process of its own:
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
  COUNTS = /^(\d+) runs, (\d+) assertions, (\d+) failures, (\d+) errors, (\d+) skips$/

  def initialize(files, args, jobs:, shard: "1/1")
    nth, of = shard.match(%r{\A(\d+)/(\d+)\z})&.captures&.map(&:to_i)
    abort "SHARD is 1/4 to 4/4, not #{shard}" unless nth&.between?(1, of)

    # The longest files first: a long one started last would run on alone.
    files = files.sort_by { |f| [-File.size(f), f] }
    @files = files.select.with_index { |_, i| i % of == nth - 1 }
    @args = args
    @jobs = jobs
    @running = {}
    @totals = [0] * 5
    @failed = []
    @times = {}
  end

  def call
    abort "no test files" if @files.empty?

    started = now
    total = @files.size
    until @files.empty? && @running.empty?
      start(@files.shift) while @files.any? && @running.size < @jobs
      finish(*Process.wait2)
    end
    report(total, now - started)
    @failed.empty? && @totals.first.positive?
  end

  private

  def start(file)
    log = Tempfile.new("wf-test")
    pid = fork do
      $stdout.reopen(log.path, "w")
      $stderr.reopen($stdout)
      $stdout.sync = true
      $stdin.reopen(File::NULL)
      $PROGRAM_NAME = file
      ARGV.replace(@args)
      load File.expand_path(file)
    end
    @running[pid] = [file, log, now]
  end

  def finish(pid, status)
    file, log, started = @running.delete(pid)
    @times[file] = now - started
    out = File.read(log.path, encoding: "UTF-8")
    log.close!
    # No counts: the file died, or exited, before its tests were done.
    counts = out.scan(COUNTS).last
    counts&.each_with_index { |n, i| @totals[i] += n.to_i }
    return if counts && (status.success? || out.include?("\nNothing ran for filter: "))

    @failed << file
    puts "== #{file} (#{status})", out
  end

  def report(total, seconds)
    puts "Slowest: #{@times.max_by(5) { |_, t| t }.map { |f, t| format("%s %.1fs", File.basename(f), t) }.join(", ")}"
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
