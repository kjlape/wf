# frozen_string_literal: true

require "io/console"
require "rbconfig"
require "set"
require_relative "actions/answer"
require_relative "actions/reply"
require_relative "actions/dismiss"
require_relative "views/runs"
require_relative "tui/app"
require_relative "tui/frame"
require_relative "tui/painter"
require_relative "tui/input"
require_relative "tui/code_stamp"
require_relative "tui/workflow_trust"
require_relative "tui/waiting_runs"
require_relative "tui/start_run"

module Wf
  # `wf tui`. The loop: input or tick -> App#update -> Frame.build -> Painter.
  # The only part of wf that requires a TUI gem.
  module Tui
    module_function

    # The command line this process was started with, to exec on R.
    def own_argv = [RbConfig.ruby, File.expand_path($PROGRAM_NAME), *ARGV]

    # A real terminal: raw mode on the tty, the alternate screen, and both
    # restored however the loop ends. On R (once the code stamp says the
    # code on disk is newer) the loop closes the painter, raw mode is left,
    # and the same command line is exec'd with the same environment.
    # clean: run -> the one line a one-run clean printed (Clean.line).
    # waiting: WaitingRuns. Runs still being started are waited for before
    # this returns or execs, and what became of those the TUI didn't get to
    # tell is printed, to out and err.
    def start(store:, owner_key_id:, stdin:, out:, clock:, err: $stderr, key: nil, stamp: -> { CodeStamp.of },
              exec: Kernel.method(:exec), argv: own_argv, env: ENV.to_h, clean: nil, trust: nil, workflow: nil,
              workflows: nil, start: nil, adapter: nil, resolver: nil, resume: nil, paused: nil, stop: nil, daemon: nil,
              detach: nil, waiting: nil)
      painter = Painter.new(out)
      restart = lambda do
        stdin.cooked! if stdin.tty?
        waiting&.wait
        waiting&.tell(out, err)
        exec.call(env, *argv)
      end
      go = lambda do
        run(store: store, owner_key_id: owner_key_id, key: key, input: Input.new(stdin), painter: painter, clock: clock,
            stamp: stamp, restart: restart, clean: clean, trust: trust, workflow: workflow, workflows: workflows,
            start: start, adapter: adapter, resolver: resolver, resume: resume, paused: paused, stop: stop,
            daemon: daemon, detach: detach, waiting: waiting)
      end
      code =
        begin
          ended = stdin.tty? ? stdin.raw { go.call } : go.call
          waiting&.wait # out of raw mode, so Ctrl-C ends the wait
          ended
        rescue Interrupt
          0
        end
      waiting&.tell(out, err)
      code
    end

    # A blob the App asks for is read here and handed back as App::Loaded.
    # A submitted answer goes through Actions::Answer, exactly as `wf answer`
    # does, and its result goes back to the App. After an Ok the store is
    # polled again at once, so the answered entry goes away. The store is
    # also polled at once when the App lacks the run view or list it shows.
    # stamp: the code stamp, read at start and on every poll; once a fresh
    # one is newer, polls say outdated. When the App asks for a restart, the
    # painter is closed before restart is called.
    # A clean the App asks for goes to clean (run -> its line), and the line
    # comes back as App::Cleaned.
    # workflow: the workflow.rb `wf run` would read here, checked against the
    # trust store on every poll; a review and a trust the App asks for go
    # through WorkflowTrust.
    # waiting: WaitingRuns: what the review counts, and a trust starts in the
    # background, its notice coming back as App::WaitingStarted.
    # workflows: -> App::Workflows, for n; start: (workflow, request) ->
    # StartRun::Ok or Rejected, for its ctrl-s (StartRun.via_daemon while the
    # daemon runs, else StartRun.call, in a tab of the TUI's host mux).
    # resume: run -> StartRun::ResumeOk or Rejected, for y on a stale run.
    # paused: run -> StartRun::ResumeOk or Rejected, for y on a paused run
    # (in the daemon, cycle daemon 13).
    # stop: why -> the notice, for S: starts a stop of every run on the
    # machine and returns at once (never waits, never kills).
    # daemon: -> App::Machine, asked on every poll for the top line.
    # detach: run -> the notice, for y on D (a run a terminal holds): runs
    # `wf detach <run>`, which may wait up to about 30 s.
    # adapter: the mux, for notifications of new inbox entries (with :notify).
    # resolver: ->(mux) { adapter } for g, given the viewed run's recorded mux
    # ({kind:, socket:}, Muxes.of_run).
    def run(store:, owner_key_id:, input:, painter:, clock:, interval: 1, key: nil, stamp: nil, restart: nil,
            clean: nil, trust: nil, workflow: nil, workflows: nil, start: nil, adapter: nil, resolver: nil, resume: nil,
            paused: nil, stop: nil, daemon: nil, detach: nil, waiting: nil)
      app = App.new(owner_key_id: owner_key_id, state_dir: store.root)
      painter.open
      closed = false
      started = stamp&.call
      notifier = Notifier.new(adapter)
      polled = nil
      until app.quit?
        if polled.nil? || app.wants_poll? || clock.now - polled >= interval
          outdated = app.outdated || newer?(stamp, started)
          untrusted = WorkflowTrust.untrusted(workflow, trust) if trust && workflow
          behind = WorkflowTrust.behind(workflow) if workflow
          app = app.update(poll(store, owner_key_id, clock.now, app, outdated: outdated, untrusted: untrusted,
                                                                      behind: behind, machine: daemon&.call))
          notifier.poll(app.entries) unless app.error
          polled = clock.now
        end
        if app.wants_started? && (said = waiting&.take)
          app = app.update(App::WaitingStarted.new(text: said))
        end
        height, width = painter.size
        app = app.update(App::Resize.new(height: height, width: width)) if [height, width] != [app.height, app.width]
        painter.paint(Frame.build(app, width: width, height: height))
        event = input.next_event([interval - (clock.now - polled), 0].max)
        event = Frame.tap(app, event, width: width, height: height) if event.is_a?(Input::Tap)
        app = app.update(event) if event
        if app.restart?
          painter.close
          closed = true
          restart&.call
          break
        end
        app = app.update(load(store, app.load)) if app.load
        if app.workflows
          app = app.update(workflows ? workflows.call : App::Workflows.new(names: [], error: "wf: cannot start runs here"))
        end
        app = app.update(App::Focused.new(text: focus(resolver, store, app.focus))) if app.focus
        app = app.update(reviewed(workflow, app.review.digest, waiting: waiting)) if app.review
        app = app.update(trust_it(workflow, trust, app.trust, waiting: waiting)) if app.trust
        if app.clean
          run = app.clean.run
          app = app.update(App::Cleaned.new(text: clean ? clean.call(run) : "#{run}: wf clean is not available here"))
        end
        if app.resume
          app = app.update(App::Resumed.new(text: resume_notice(app.resume.paused ? paused : resume, app.resume.run)))
        end
        app = app.update(App::Detached.new(text: detach_notice(detach, app.detach.run))) if app.detach
        app = app.update(App::Stopped.new(text: stop ? stop.call(app.stop.why) : "wf: cannot stop runs here")) if app.stop
        next unless app.submit

        app = app.update(App::Answered.new(submit(store, app.submit, key, start: start)))
        polled = nil unless app.mode == :form
      end
      0
    ensure
      painter.close unless closed
    end

    # y on a stale or paused run: the notice for what resume (run -> StartRun::ResumeOk
    # or Rejected) did.
    def resume_notice(resume, run)
      result = resume ? resume.call(run) : StartRun::Rejected.new(message: "wf: cannot resume runs here")
      return result.message unless result.is_a?(StartRun::ResumeOk)

      result.tab ? "resuming #{run} in #{result.word} #{result.tab}" : "resuming #{run} in the daemon"
    end

    # y on D: the notice for what detach (run -> its line) said.
    def detach_notice(detach, run) = detach ? detach.call(run) : "wf: cannot detach runs here"

    # nil once focused, else why not, or the adapter's own notice (tmux's
    # attach command, cycle multiplexers 08). Through the mux the run
    # recorded (cycle multiplexers 03), with the run's own id in the handle.
    def focus(resolver, store, f)
      return "no multiplexer here" unless resolver

      mux = Muxes.of_run(store, f.run)
      adapter = resolver.call(mux)
      handle = Adapter::Handle.new(f.tab, f.pane, store.respond_to?(:route) ? store.route(f.run).last : f.run)
      return "#{f.role}'s window is closed" unless adapter.window_exists?(handle)

      begin
        adapter.focus(handle)
      rescue NotImplementedError
        "wf: mux #{mux[:kind].inspect} can't focus yet"
      end
    rescue Adapter::Error, Store::Error => e
      e.message
    end

    # One notification from the TUI's mux per new waiting, asked or blocked entry (a run,
    # a kind and a step), never twice, and none for the first poll's.
    class Notifier
      KINDS = %i[waiting asked blocked].freeze

      def initialize(adapter)
        @adapter = adapter if adapter&.capabilities&.include?(:notify)
        @seen = nil
      end

      def poll(entries)
        return unless @adapter

        now = entries.select { |e| KINDS.include?(e.kind) }
        fresh = @seen ? now.reject { |e| @seen.include?(id(e)) } : []
        @seen = (@seen || Set.new) | now.map { |e| id(e) }
        fresh.each { |e| notify(e) }
      end

      private

      def id(e) = [e.run, e.kind, e.step]

      def notify(e)
        body = Views::Inbox.first_line(e.kind == :blocked ? e.text : e.question)
        @adapter.notify(title: "wf: #{e.run} #{e.kind}", body: "#{e.step}: #{body}")
      rescue Adapter::Error
        nil
      end
    end

    def reviewed(workflow, digest, notice: nil, waiting: nil)
      text, note = WorkflowTrust.review(workflow, digest, waiting: waiting ? waiting.count(digest) : 0)
      App::Reviewed.new(digest: digest, text: text, note: note, notice: notice)
    end

    # Trusted, its waiting runs being started, or the new version's review
    # when workflow.rb changed.
    def trust_it(workflow, trust, it, waiting: nil)
      if WorkflowTrust.trust(workflow, it.digest, trust, it.note) == :trusted
        waiting&.start(it.digest)
        return App::Trusted.new(digest: it.digest)
      end

      fresh = WorkflowTrust.digest_of(workflow)
      return App::Trusted.new(digest: it.digest, refused: "workflow.rb is gone; nothing was trusted") unless fresh

      reviewed(workflow, fresh, notice: "workflow.rb changed while you read it; t again", waiting: waiting)
    end

    def newer?(stamp, started)
      return false unless stamp && started

      now = stamp.call
      !now.nil? && now > started
    end

    # An answer goes through Actions::Answer, a reply through Actions::Reply
    # and a dismissal through Actions::Dismiss, exactly as `wf answer`,
    # `wf reply` and `wf dismiss` do.
    # A reply that picked an option passes it as pick: (`wf reply --pick`);
    # one without passes exactly what a plain `wf reply` does.
    # An answer is for the visit, or the question, its form was opened on, and
    # refused once that is over.
    # A start goes to start (StartRun.call, as the CLI builds it).
    # With Stores (every project's root), the action goes to the run's root.
    def submit(store, s, key, answer: Actions::Answer, reply: Actions::Reply, dismiss: Actions::Dismiss, start: nil)
      if s.kind != :start && store.respond_to?(:route)
        routed, run = store.route(s.run)
        return submit(routed, s.with(run: run), key, answer: answer, reply: reply, dismiss: dismiss, start: start)
      end

      case s.kind
      when :start
        start ? start.call(s.exit, s.text) : StartRun::Rejected.new(message: "wf: cannot start runs here")
      when :reply
        reply.call(store: store, run: s.run, text: s.text, key: key, **({ pick: s.pick } if s.pick),
                   **({ question: s.opened_by } if s.opened_by))
      when :dismiss
        dismiss.call(store: store, run: s.run, text: s.text, key: key)
      else
        answer.call(store: store, run: s.run, exit: s.exit, text: s.text, key: key, turn: s.opened_by)
      end
    end

    # The inbox always (a from the run view needs its entry), plus the run
    # view or the runs list when the App shows one.
    # machine's held marks the runs a terminal holds.
    def poll(store, owner_key_id, now, app = nil, outdated: false, untrusted: nil, behind: nil, machine: nil)
      held = machine&.held
      App::Poll.new(entries: Views::Inbox.build(store, owner_key_id: owner_key_id, now: now, held: held), now: now,
                    view: app&.viewing && Views::Run.build(store, run: app.viewing, now: now, held: held),
                    runs: (Views::Runs.build(store, now: now, held: held) if app&.mode == :runs),
                    live: store.live_runs.size,
                    outdated: outdated, untrusted: untrusted, behind: behind, machine: machine)
    rescue Store::Error => e
      App::Poll.new(entries: nil, now: now, error: e.message, outdated: outdated, untrusted: untrusted, behind: behind,
                    machine: machine)
    end

    def load(store, request)
      App::Loaded.new(ref: request.ref, text: store.blob(request.ref))
    rescue Store::Error => e
      App::Loaded.new(ref: request.ref, error: e.message)
    end
  end
end
