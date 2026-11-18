# frozen_string_literal: true

require "stringio"

module Wf
  # `wf clean`: removes what ended runs leave behind (the worktree, the
  # wf/<run> branch and the tabs) when nothing would be lost (decision C):
  # the run has a run.ended, its worktree has no uncommitted changes, and its
  # branch head is already on the recorded base. `--force <run>` drops one
  # ended run that is not safe. A running or stale run is never touched. The
  # log and blobs are kept, and nothing is written to the log.
  class Clean
    ENDED = %i[done blocked interrupted].freeze

    def initialize(store:, repo:, adapter:, out:, err:)
      @store = store
      @repo = repo
      @adapter = adapter
      @out = out
      @err = err
    end

    # One named run without --force, as `wf clean` cleans it (the TUI's c):
    # its one line, the line `wf clean` prints for it, or
    # `<run>: nothing to clean` where `wf clean` prints nothing.
    def self.line(store:, repo:, adapter:, run:)
      out = StringIO.new
      err = StringIO.new
      new(store: store, repo: repo, adapter: adapter, out: out, err: err).call(run: run)
      (out.string + err.string).lines.last&.chomp || "#{run}: nothing to clean"
    rescue Git::Error, Store::Error => e
      "#{run}: failed: #{e.message}"
    end

    # Exit code: 0 when everything tried succeeded, 1 when anything failed
    # (or --force named a run it cannot clean). run: only that run, never
    # forced.
    def call(force: nil, dry_run: false, run: nil)
      named = force || run
      if named && !@store.runs.include?(named)
        @err.puts "wf: no run #{named} in #{@store.root}"
        return 1
      end

      runs = named ? [named] : @store.runs
      runs.map { |r| clean_run(r, force: !force.nil?, dry_run: dry_run) }.all? ? 0 : 1
    end

    private

    # One run: prints at most one line and returns false when it failed.
    def clean_run(run, force:, dry_run:)
      events = @store.events(run)
      s = Projection.fold(events)
      # The live run first: the runner appends run.ended before it releases
      # the lock, so an ended log can still be the live run's.
      live = @store.live?(run)
      if live || !ENDED.include?(s.state)
        why = live ? "running" : "stale (no run.ended and no runner holds it)"
        say run, "left alone: #{why}#{"; --force cleans only an ended run" if force}"
        return !force
      end

      created = events.find { |e| e["type"] == "worktree.created" }&.dig("payload") || {}
      base = created["base"]
      path = created["path"] if created["path"] && Dir.exist?(created["path"])
      branch = created["branch"] if created["branch"] && @repo && Git.branch_head(@repo, created["branch"])
      tabs, tab_error = open_tabs(events)
      # With the mux unreachable and no worktree or branch left, there is
      # nothing to do now; its tabs are still recorded for a later clean.
      return true if path.nil? && branch.nil? && (tabs.empty? || tab_error)

      unless force
        why = unsafe(run, path, branch, base)
        return say(run, "left alone: #{why}") || true if why
      end
      thrown = thrown_away(branch, base) if force && branch && !dry_run

      done, failures = dry_run ? plan(path, branch, tabs) : remove(path, branch, tabs, force: force)
      failures << "tabs left open (#{tab_error})" if tab_error
      parts = done.empty? ? [] : ["#{dry_run ? "would clean" : "cleaned"}: #{done.join(", ")}"]
      say run, [*parts, *failures, *thrown].join("; ")
      failures.empty?
    rescue Git::Error => e
      say run, "failed: #{e.message}"
      false
    end

    # Why dropping this run would lose work, or nil when it would not.
    def unsafe(run, path, branch, base)
      return "uncommitted changes in #{path} (wf clean --force #{run} drops them)" if path && Git.dirty?(path)
      return unless branch && (ahead = Git.ahead(@repo, base, branch)).positive?

      "#{branch} has #{commits(ahead)} not on #{base} (wf clean --force #{run} drops it)"
    end

    # What --force drops, and how to get it back.
    def thrown_away(branch, base)
      sha = Git.git!(@repo, "rev-parse", "--short", branch, fail: "wf: cannot read #{branch}").strip
      "threw away #{branch} at #{sha} (#{commits(Git.ahead(@repo, base, branch))} past #{base}; " \
        "recover with: git branch #{branch} #{sha})"
    end

    def plan(path, branch, tabs)
      done = []
      done << "remove worktree #{path}" if path
      done << "delete branch #{branch}" if branch
      done << "close #{count(tabs.size, "tab")}" unless tabs.empty?
      [done, []]
    end

    def remove(path, branch, tabs, force:)
      done = []
      failures = []
      attempt(failures) { Git.remove_worktree(@repo, path, force: force) && done << "removed worktree #{path}" } if path
      attempt(failures) { Git.delete_branch(@repo, branch, force: force) && done << "deleted branch #{branch}" } if branch
      unless tabs.empty?
        begin
          tabs.each { |id| @adapter.close(Adapter::Handle.new(id, nil)) }
          done << "closed #{count(tabs.size, "tab")}"
        rescue Adapter::Error => e
          failures << "tabs left open (#{e.message})"
        end
      end
      [done, failures]
    end

    def attempt(failures)
      yield
    rescue Git::Error => e
      failures << e.message
    end

    # The tabs its session.opened events recorded that are still open, or
    # the mux's error when it cannot be asked.
    def open_tabs(events)
      ids = events.select { |e| e["type"] == "session.opened" }.map { |e| e.dig("payload", "tab_id") }.compact.uniq
      [ids.select { |id| @adapter.tab_exists?(id) }, nil]
    rescue Adapter::Error => e
      [[], e.message]
    end

    def commits(n) = count(n, "commit")
    def count(n, noun) = "#{n} #{noun}#{"s" unless n == 1}"

    def say(run, text)
      @out.puts "#{run}: #{text}"
      nil
    end
  end
end
