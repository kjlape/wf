# frozen_string_literal: true

require "json"
require_relative "../bundle"
require_relative "../trust"
require_relative "../visible"

module Wf
  class Waiting
    # What changed in a workflow since the version the owner last trusted: the
    # code of its project's latest run whose code is still trusted.
    #   since: the day that version was trusted, "2026-12-03"
    #   diffs: a unified diff for each file that changed, came or went, as
    #          bytes: not made visible yet, but for the names
    Changes = Data.define(:since, :diffs)

    class Changes
      # nil when there's nothing to compare the bundle with, or any doubt
      # about it: then it's to be shown in full. store: its project's, which
      # may have other projects' runs too; ours: whether a run of the store's
      # is the project's, asked of few.
      def self.find(bundle, store:, trust:, ours: ->(_run) { true })
        digest = last_trusted(store, trust, ours) or return
        since = File.mtime(File.join(trust.dir, digest)).strftime("%Y-%m-%d")
        bytes = File.binread(store.blob_path(digest))
        return unless Trust.digest(bytes) == digest

        base = Bundle.parse(bytes)
        # Bytes that wf itself wouldn't write for those files, or another file
        # run first: a diff of the files would not be all that differs.
        return unless base.digest == digest && base.main_path == bundle.main_path

        diffs = diffs(base.sources, bundle.sources)
        new(since: since, diffs: diffs) if diffs.any?
      rescue StandardError
        nil # the base is gone or can't be read, whatever the reason
      end

      class << self
        private

        # The digest of the latest run of ours whose code is trusted, or nil.
        def last_trusted(store, trust, ours)
          bound = store.runs.filter_map { |run| bound(store, run) }.select { |e| trust.trusted?(e["payload"]["digest"]) }
          latest_first = bound.sort_by { |e| e.values_at("ts", "run") }.reverse
          latest_first.find { |e| ours.(e["run"]) }&.dig("payload", "digest")
        end

        # The run's workflow.bound, always its log's first line; nil when it
        # can't be read.
        def bound(store, run)
          e = JSON.parse(File.open(store.events_path(run), &:readline).force_encoding(Encoding::UTF_8))
          e if e["type"] == "workflow.bound" && [e["ts"], e["run"], e["payload"]["digest"]].all?(String)
        rescue StandardError
          nil
        end

        # Of { path => source }, in their order, then of those that went.
        def diffs(old, new)
          (new.keys | old.keys).filter_map do |path|
            a, b = [old, new].map { |files| files[path]&.b }
            next if a == b

            from, to = [a, b].map { |source| source ? Visible.line(path).b : "/dev/null" }
            "--- #{from}\n+++ #{to}\n".b + Diff.hunks(a.to_s.lines, b.to_s.lines)
          end
        end
      end

      # A unified diff of two lists of lines.
      module Diff
        CONTEXT = 3
        # Past so many lines gone or come the shortest diff takes too long to
        # find, and everything between the first and the last is in this one.
        MOST = 1000

        module_function

        def hunks(a, b)
          edits = edits(a, b)
          changed = edits.each_index.reject { |i| edits[i][0] == " " }
          ranges = changed.slice_when { |i, j| j - i > 2 * CONTEXT + 1 }
                          .map { |is| ([is.first - CONTEXT, 0].max)..([is.last + CONTEXT, edits.size - 1].min) }
          ranges.map { |r| hunk(edits[...r.begin], edits[r]) }.join
        end

        def hunk(before, edits)
          ranges = %w[- +].map do |mark|
            skipped, size = [before, edits].map { |list| list.count { |m, _| m == " " || m == mark } }
            "#{mark}#{size.zero? ? skipped : skipped + 1},#{size}"
          end
          lines = edits.map { |mark, line| line.end_with?("\n") ? mark + line : "#{mark}#{line}\n\\ No newline at end of file\n".b }
          "@@ #{ranges.join(" ")} @@\n#{lines.join}".b
        end

        # [[" ", line] for each kept, ["-", line] gone, ["+", line] come].
        def edits(a, b)
          first = a.zip(b).take_while { |x, y| x == y }.size
          last = a.drop(first).reverse.zip(b.drop(first).reverse).take_while { |x, y| x == y }.size
          gone, come = [a, b].map { |list| list[first...(list.size - last)] }
          middle = shortest(gone, come) || [*gone.map { |l| ["-", l] }, *come.map { |l| ["+", l] }]
          [*a.first(first).map { |l| [" ", l] }, *middle, *a.last(last).map { |l| [" ", l] }]
        end

        # Myers' shortest edits from a to b; nil when it takes over MOST. For
        # each number of edits: how far into a each diagonal (k: how many more
        # lines of a than of b are behind) gets with so many.
        def shortest(a, b)
          far = { 1 => 0 }
          steps = []
          (0..[a.size + b.size, MOST].min).each do |n|
            steps << far.dup
            (-n..n).step(2) do |k|
              x = down?(far, n, k) ? far[k + 1] : far[k - 1] + 1
              x += 1 while x < a.size && x - k < b.size && a[x] == b[x - k]
              far[k] = x
              return walk_back(steps, a, b) if x >= a.size && x - k >= b.size
            end
          end
          nil
        end

        # Whether the n edits' way to diagonal k ends in a line of b that came.
        def down?(far, n, k) = k == -n || (k != n && far[k - 1] < far[k + 1])

        def walk_back(steps, a, b)
          x = a.size
          y = b.size
          edits = []
          steps.each_with_index.reverse_each do |far, n|
            k = x - y
            come = down?(far, n, k)
            from = n.zero? ? 0 : (come ? far[k + 1] : far[k - 1] + 1)
            edits << [" ", a[x -= 1]] while x > from
            y = x - k
            next if n.zero?

            edits << (come ? ["+", b[y -= 1]] : ["-", a[x -= 1]])
          end
          edits.reverse
        end
      end
      private_constant :Diff
    end
  end
end
