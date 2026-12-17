# frozen_string_literal: true

require "stringio"

module Wf
  # `wf clean`: removes what ended runs leave behind (the worktree, the
  # wf/<run> branch and the tabs) when nothing would be lost (decision C):
  # the run has a run.ended (read from the log, whatever its cause), its
  # worktree has no uncommitted changes, and its branch head is already on
  # the recorded base or on a remote-tracking ref (a pushed branch, such as
  # one a pull request was opened from, before it merges). `--force <run>`
  # drops one ended run that is not safe, and is the only way to drop one that ended in error or one that is stale
  # (it then ends the run as abandoned). A live or paused run is never
  # touched. A run whose workflow has a cleanup, and whose log has none,
  # runs it before anything is removed (cycle mvp-closeout 01); a run whose
  # cleanup failed is kept without --force. The log and blobs are kept; only that cleanup
  # and an abandoned run's run.ended write to the log.
  class Clean
    ABANDONED = { "cause" => "error", "reason" => "abandoned" }.freeze

    # cleanup: a LateCleanup. resolver: ->(mux) { adapter }, for the mux
    # each run recorded (Muxes.of_run, cycle multiplexers 03), asked once per
    # {kind, socket} in a call; adapter: one adapter for every run instead
    # (tests).
    def initialize(store:, repo:, out:, err:, adapter: nil, resolver: nil, cleanup: nil)
      @cleanup = cleanup
      @store = store
      @repo = repo
      @adapter = adapter
      @resolver = resolver
      @adapters = {}
      @out = out
      @err = err
    end

    # One named run without --force, as `wf clean` cleans it (the TUI's c):
    # its one line, the line `wf clean` prints for it, or
    # `<run>: nothing to clean` where `wf clean` prints nothing.
    def self.line(store:, repo:, run:, adapter: nil, resolver: nil, cleanup: nil)
      out = StringIO.new
      err = StringIO.new
      new(store: store, repo: repo, adapter: adapter, resolver: resolver, out: out, err: err, cleanup: cleanup)
        .call(run: run)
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
    # The live run first: the runner appends run.ended before it releases
    # the lock, so an ended log can still be the live run's. A clean that
    # changes anything then holds the run's lock until it is done, so a
    # resume that takes the run meanwhile (the daemon's recovery, wf resume)
    # leaves it to the resume, and none starts while clean works.
    def clean_run(run, force:, dry_run:)
      return left_alone_live(run, force) if @store.live?(run)
      return clean_unheld(run, force: force, dry_run: true) if dry_run

      @store.hold_run(run) { clean_unheld(run, force: force, dry_run: false) }
    rescue Store::Locked
      left_alone_live(run, force)
    end

    def left_alone_live(run, force)
      say run, "left alone: running#{"; --force cleans only an ended or stale run" if force}"
      !force
    end

    # A run no runner holds.
    def clean_unheld(run, force:, dry_run:)
      events = @store.events(run)
      s = Projection.fold(events)
      # --force <run> abandons a stale run: its runner is gone, so it ends as
      # abandoned once its cleanup has run (cycle mvp-closeout 01). A paused
      # run is not over and not stale: it waits for wf daemon resume (cycle
      # daemon D4), so nothing cleans it.
      ended = events.reverse_each.find { |e| e["type"] == "run.ended" }
      stale = ended.nil? && s.running?
      unless ended || (stale && force)
        if s.state == :paused
          say run, "left alone: paused (wf daemon resume #{run} carries it on)" \
                   "#{"; --force cleans only an ended or stale run" if force}"
        else
          say run, "left alone: stale (no run.ended and no runner holds it); #{force_cleans(run)}"
        end
        return !force
      end

      created = events.find { |e| e["type"] == "worktree.created" }&.dig("payload") || {}
      base = created["base"]
      path = created["path"] if created["path"] && Dir.exist?(created["path"])
      head = Git.branch_head(@repo, created["branch"]) if created["branch"] && @repo
      branch = created["branch"] if head
      tabs, tab_error, adapter = open_tabs(events, run)
      # With the mux unreachable and no worktree or branch left, there is
      # nothing to do now; its tabs are still recorded for a later clean.
      due, failed = cleanup_of(run, events, created)
      if path.nil? && branch.nil? && (tabs.empty? || tab_error) && !due
        abandon(run) if stale && !dry_run
        return true
      end

      # A run that ended in error (a Ctrl-C, an exception) may still be wanted
      # back, so only the owner abandons it, with --force.
      if ended && s.state == :error && !force
        reason = ended.dig("payload", "reason")
        return say(run, "left alone: ended in error#{" (#{reason})" if reason}; #{force_cleans(run)}") || true
      end

      # The remote has head, the commit read above: the branch is deleted
      # only while it is still there, so a later commit (a cleanup's) is kept.
      pushed = Git.on_remote(@repo, head) if branch && Git.ahead(@repo, base, head).positive?
      unless force
        why = unsafe(run, path, branch, base, pushed) || (failed && "#{failed}; #{force_cleans(run)}")
        return say(run, "left alone: #{why}") || true if why
      end

      ran, broke = run_cleanup(run, events, due, stale ? ABANDONED : nil) if due && !dry_run
      return say(run, "left alone: #{broke}; #{force_cleans(run)}") || false if broke && !force

      thrown = thrown_away(branch, base) if force && !pushed && branch && !dry_run
      done, failures = if dry_run
                         plan(path, branch, tabs, pushed)
                       else
                         remove(path, branch, tabs, adapter, force: force, pushed: pushed, head: head)
                       end
      done.unshift(dry_run ? "run cleanup #{due}" : "ran cleanup #{due}") if due && (dry_run || ran)
      failures.unshift(broke) if broke
      done << "#{dry_run ? "end" : "ended"} the run (abandoned)" if stale && (dry_run || abandon(run))
      failures << "tabs left open (#{tab_error})" if tab_error
      parts = done.empty? ? [] : ["#{dry_run ? "would clean" : "cleaned"}: #{done.join(", ")}"]
      say run, [*parts, *failures, *failed, *thrown].join("; ")
      failures.empty?
    rescue Git::Error => e
      say run, "failed: #{e.message}"
      false
    end

    # [the script of a cleanup still due, what to say of one that failed].
    # Due: the workflow has one, no cleanup.ended covers the log, a step was
    # entered (before one, nothing is set up) and the directory it runs in is
    # still there.
    def cleanup_of(run, events, created)
      script = events.find { |e| e["type"] == "workflow.bound" }&.dig("payload", "cleanup") or return
      if (ended = Executors::Cleanup.finished(events))
        return [nil, (failure(run, ended) unless ended["ok"])]
      end
      return if created["path"] && !Dir.exist?(created["path"])

      [(script if events.any? { |e| e["type"] == "step.entered" }), nil]
    end

    # Runs the due cleanup; clean_run holds the run's lock. [true, nil] when
    # it worked, else [false, why].
    def run_cleanup(run, events, script, ending)
      raise LateCleanup::NotRun, "this wf clean cannot run scripts" unless @cleanup

      ending ||= events.reverse_each.find { |e| e["type"] == "run.ended" }["payload"].slice("cause", "reason", "message")
      ended = @cleanup.call(@store, run, ending)
      ended["ok"] ? [true, nil] : [false, failure(run, ended)]
    rescue LateCleanup::NotRun => e
      [false, "cleanup #{script} not run (#{e.message})"]
    end

    # Ends a stale run nobody can resume now, so it leaves the inbox.
    # clean_run holds the run's lock.
    def abandon(run)
      @store.append(run, type: "run.ended", author: Projection::RUNNER, payload: ABANDONED.merge("rc" => 1))
      true
    end

    def failure(run, ended) = "cleanup #{ended["script"]} failed (#{Executors::Cleanup.why(ended)}; wf show #{run})"

    def force_cleans(run) = "wf clean --force #{run} cleans it"

    # Why dropping this run would lose work, or nil when it would not.
    # pushed: the remote-tracking ref that has the branch's head, if any.
    def unsafe(run, path, branch, base, pushed)
      return "uncommitted changes in #{path} (wf clean --force #{run} drops them)" if path && Git.dirty?(path)
      return if pushed || !branch || (ahead = Git.ahead(@repo, base, branch)).zero?

      "#{branch} has #{commits(ahead)} not on #{base} (wf clean --force #{run} drops it)"
    end

    # What --force drops, and how to get it back.
    def thrown_away(branch, base)
      sha = Git.git!(@repo, "rev-parse", "--short", branch, fail: "wf: cannot read #{branch}").strip
      "threw away #{branch} at #{sha} (#{commits(Git.ahead(@repo, base, branch))} past #{base}; " \
        "recover with: git branch #{branch} #{sha})"
    end

    def plan(path, branch, tabs, pushed)
      done = []
      done << "remove worktree #{path}" if path
      done << "delete branch #{branch}#{on(pushed)}" if branch
      done << "close #{count(tabs.size, "tab")}" unless tabs.empty?
      [done, []]
    end

    # A pushed branch is not on the base, so git branch -d would refuse it.
    # It is deleted at head, the commit clean found on the pushed remote
    # ref, or kept when it has moved since.
    def remove(path, branch, tabs, adapter, force:, pushed: nil, head: nil)
      done = []
      failures = []
      attempt(failures) { Git.remove_worktree(@repo, path, force: force) && done << "removed worktree #{path}" } if path
      if branch
        attempt(failures) do
          if pushed && !force
            Git.delete_branch_at(@repo, branch, head)
          else
            Git.delete_branch(@repo, branch, force: force)
          end
          done << "deleted branch #{branch}#{on(pushed)}"
        end
      end
      unless tabs.empty?
        begin
          tabs.each { |handle| adapter.close(handle) }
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

    # Handles to the windows its session.opened events recorded (window_id,
    # or tab_id in a log from before cycle multiplexers) that are still open,
    # or the mux's error when it cannot be asked (or wf has no adapter for
    # it); then the run's adapter.
    def open_tabs(events, run)
      ids = events.select { |e| e["type"] == "session.opened" }
                  .map { |e| e.dig("payload", "window_id") || e.dig("payload", "tab_id") }.compact.uniq
      return [[], nil] if ids.empty?

      adapter = adapter_of(run)
      [ids.map { |id| Adapter::Handle.new(id, nil, run) }.select { |h| adapter.window_exists?(h) }, nil, adapter]
    rescue Adapter::Error => e
      [[], e.message]
    end

    # The adapter of the mux run recorded: the injected one, else the
    # resolver's, built once per {kind, socket}.
    def adapter_of(run)
      return @adapter if @adapter
      raise Adapter::Error, "no multiplexer here" unless @resolver

      mux = Muxes.of_run(@store, run)
      @adapters[mux] ||= @resolver.call(mux)
    end

    def on(remote) = remote ? " (on #{remote})" : ""
    def commits(n) = count(n, "commit")
    def count(n, noun) = "#{n} #{noun}#{"s" unless n == 1}"

    def say(run, text)
      @out.puts "#{run}: #{text}"
      nil
    end
  end
end
