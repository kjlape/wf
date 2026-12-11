# frozen_string_literal: true

require "socket"
require "shellwords"
require "digest"
require_relative "projection"
require_relative "signatures"
require_relative "render"
require_relative "git"
require_relative "agent_env"
require_relative "script_runner"
require_relative "run_context"
require_relative "executors/agent"
require_relative "executors/script"
require_relative "executors/fallback"
require_relative "executors/cleanup"
require_relative "executors/human"
require_relative "daemon/stop_flag"
require_relative "detach_signal"

module Wf
  # The `wf run` process: binds a workflow, runs its block, performs each
  # step the block asks for, and appends runner-authored events. All state it
  # needs can be rebuilt from the log, except the live adapter handles.
  class Runner
    # What an executor hands back: either a reported exit (with its result
    # text), or the end of the run.
    Reported = Struct.new(:exit, :cause_ref, :turn, :text_ref, keyword_init: true)
    # message: the workflow author's words, only for a halt.
    Ended = Struct.new(:cause, :reason, :rc, :message, keyword_init: true)
    Session = Struct.new(:role, :handle, :signal, :adopted, keyword_init: true)

    AUTHOR = "runner"

    class Error < StandardError; end

    # Unwinds the workflow block when a step ends the run. Not a
    # StandardError, so a `rescue` in the workflow's Ruby cannot swallow it.
    class Halt < Exception # rubocop:disable Lint/InheritException
      attr_reader :ended

      def initialize(ended)
        @ended = ended
        super(ended.reason.to_s)
      end
    end

    # Unwinds the workflow block when a stop is requested (cycle daemon 06):
    # at a step boundary (waiting nil), or in place while the open step waits
    # on the owner ("owner": an owner step; "question": an agent's open,
    # unanswered question). Not a StandardError, like Halt.
    class Pause < Exception # rubocop:disable Lint/InheritException
      attr_reader :request, :waiting

      def initialize(request, waiting: nil)
        @request = request
        @waiting = waiting
        super(request[:why].to_s)
      end
    end

    # Unwinds the workflow block when the owner asks to detach the run into
    # the daemon (cycle detach 02): at a safe point that reads the stop flag,
    # waiting as Pause's. Not a StandardError, like Halt.
    class Detach < Exception # rubocop:disable Lint/InheritException
      attr_reader :request, :waiting

      def initialize(request, waiting: nil)
        @request = request
        @waiting = waiting
        super("detach")
      end
    end

    # Unwinds the workflow block when the mux goes away under a step
    # (Adapter::Unavailable: a clean reboot stops herdr before the daemon's
    # runs). Not a StandardError, like Halt.
    class Gone < Exception; end # rubocop:disable Lint/InheritException

    # The exit code of a run that paused (D12).
    PAUSED_RC = 75
    # How long the runner waits for the daemon to answer a handover.
    HANDOVER_WAIT = 60
    # The exit code of a run left for recovery because the mux went away
    # (EX_UNAVAILABLE): no run.ended, the run is stale, as after a crash.
    LEFT_RC = 69

    # The files a script's string `run:` names by relative path, hashed from
    # dir: what pin_scripts records, and what Resume uses to tell whether a
    # dead runner finished pinning. Callable run: values are not pinned.
    # An absolute path is pinned too when it is under workflow_dir, the
    # workflow's own directory (an external workflow's scripts).
    def self.pin_files(script, dir, workflow_dir: nil)
      return [] unless script.run.is_a?(String)

      tokens = begin
        Shellwords.split(script.run)
      rescue ArgumentError
        []
      end
      own = workflow_dir && "#{File.expand_path(workflow_dir)}/"
      tokens.select { |t| t.include?("/") && (!t.start_with?("/") || (own && t.start_with?(own))) }.uniq.filter_map do |t|
        file = File.expand_path(t, dir)
        { path: t, sha256: Digest::SHA256.file(file).hexdigest } if File.file?(file)
      end
    end

    # Where a run's agents work: the invocation dir, or the run's worktree.
    # subdir keeps the agent in the same repo-relative directory wf ran from.
    # base: the commit the worktree started from; base_ref: the ref it was
    # resolved from (recorded as worktree.created's base).
    Workspace = Struct.new(:root, :subdir, :group, :base, :base_ref, keyword_init: true) do
      def default_cwd = subdir.empty? ? root : File.join(root, subdir)
    end

    attr_reader :store, :definition, :workflow, :adapter, :clock, :run, :request, :limits, :poll_interval,
                :workspace, :pins, :scripts, :inputs, :owner_key, :repo_root

    def initialize(store:, definition:, workflow:, adapter:, clock:, invocation_dir:, wf_bin_dir:,
                   env: ENV.to_h, log: $stderr, poll_interval: 1, scripts: ScriptRunner.new, owner_key: nil, stop_check: nil,
                   detach_check: nil, terminal: nil, key: false, agent_env: AgentEnv::ALWAYS)
      @store = store
      @definition = definition
      @workflow = workflow
      @limits = DEFAULT_LIMITS.dup
      @explicit_turn_timeout = false
      @adapter = adapter
      @clock = clock
      @invocation_dir = invocation_dir
      @wf_bin_dir = wf_bin_dir
      @env = env
      # The whitelisted variables (Config#agent_env) every agent gets from
      # this environment, picked once; wf's own WF_* are never taken from it.
      @agent_vars = AgentEnv.select(env, agent_env).reject { |k, _| k.start_with?("WF_") }
      @log = log
      @poll_interval = poll_interval
      @sessions = {}
      @scripts = scripts
      @owner_key = owner_key
      # Answers #request with the stop request or nil (Daemon::StopFlag);
      # nil never stops.
      @stop_check = stop_check
      # Answers #request with the detach request ({by:, via:}) or nil
      # (DetachSignal); nil never detaches.
      @detach_check = detach_check
      @detach_check.on_ask = method(:asked_to_detach) if @detach_check.respond_to?(:on_ask=)
      # true when wf run or wf resume runs in the owner's terminal, false as
      # a daemon child (nil: not said). A terminal's start-up line says how
      # to detach the run; run.started records which (#holder).
      @terminal = terminal
      # true when Ctrl-\ in that terminal detaches the run (CLI#key?): only
      # then does the hint name it, as it kills a runner that doesn't trap it.
      @key = key
      @pins = {}
      @inputs = {}.freeze
    end

    # Runs to the end and returns the process exit code. run is an id the
    # caller has claimed and holds the lock for (Store#claim_run).
    # inputs: the run's named inputs (name => string), recorded on run.started
    # only when there are any.
    # on_started: called once its run.started is written.
    def start(request, run:, inputs: {}, waiting: nil, on_started: nil)
      conclude do
        refuse_while_stopping!
        @request = request
        @inputs = symbolize(inputs)
        repo = @repo_root = bind
        @run = run # set after bind: a refusal there ends nothing, as no event is written
        # The bound source is the blob that the digest names; readers load it from there.
        stored = store.put_blob(definition.source)
        raise Error, "workflow source digest mismatch" unless stored == definition.digest

        declared = { workflow: workflow.name, digest: definition.digest }
        # Recorded so wf clean knows a run has a cleanup without loading its source.
        declared[:cleanup] = definition.cleanup.script if definition.cleanup
        # The run's multiplexer, and for tmux its server: the one record of it (D15).
        declared[:mux] = { kind: mux_kind }
        declared[:mux][:socket] = definition.mux.options[:socket] if definition.mux.kind == :tmux
        bound = append("workflow.bound", **declared)
        # dir: where wf run was invoked, so a resume from elsewhere starts there.
        started = { host: Socket.gethostname, pid: Process.pid, cause: "start", runner_version: VERSION,
                    dir: File.expand_path(@invocation_dir),
                    request_ref: store.put_blob(request), **holder }
        started[:inputs] = @inputs.transform_keys(&:to_s) unless @inputs.empty?
        started[:waiting] = waiting if waiting
        append("run.started", **started)
        on_started&.call
        # Recorded resolution: replays verify the owner against this key, not
        # against whatever key is on disk later.
        if definition.human?
          append("principal.bound", role: Projection::OWNER, key_id: @owner_key.key_id, public_key: @owner_key.public_key)
        end
        @workspace = repo ? open_worktree(repo) : Workspace.new(root: @invocation_dir, subdir: "", group: run_group)
        pin_scripts
        # The step being left: where the next step.entered comes from.
        @last = { step: nil, exit: "start", cause_ref: bound["id"], turn: 0 }
        say @terminal ? "#{run} started (#{workflow.name}); #{detach_hint}" : "run #{run} started: workflow #{workflow.name}"
        RunContext.new(self, definition).instance_exec(&workflow.block)
        enter(DONE)
        finish(Ended.new(cause: "done", reason: nil, rc: 0))
      end
    end

    # Carries on a run whose runner died, from its log alone (cycle resume 01).
    # The caller (wf resume, after Resume.prepare) holds the run's lock. The
    # workflow's Ruby runs again; each step the log recorded is answered from
    # the log, and the run goes on live from the step that was open. A step
    # the Ruby asks for that the log did not record that way ends the run
    # blocked, `diverged`: there is never a second history.
    # recover: true when the daemon's recovery started it (cycle daemon 08):
    # run.recovered then records the step the log has open.
    # kept: the daemon's error when this process takes back a run the daemon
    # could not take (slice 06; a Ctrl-C meanwhile ends it once it is back):
    # no stop refuses it, as the run was never let
    # go of for good, and run.started records the error for wf detach. after:
    # the runner of this process that drove it until then; what it holds in
    # memory is used as it is, and a mux that is down is no reason to let go
    # of the run (its next agent step finds out).
    def resume(run:, recover: false, kept: nil, after: nil)
      conclude do
        refuse_while_stopping! unless kept
        events = store.events(run)
        state = Signatures.project(events)
        raise Error, "run #{run} is not stale: it ended" unless state.running? || state.state == :paused

        rebuild(events, run, after)
        @run = run
        @resumed = true
        if (paused = state.paused)
          append("run.resumed", by: "owner", paused_seq: paused[:seq])
          say "run #{run} resumed after its pause#{" (#{paused[:why]})" if paused[:why]}"
        end
        append("run.recovered", by: "daemon", **@replay.recovered, last_event_at: events.last["ts"]) if recover
        append("run.started", host: Socket.gethostname, pid: Process.pid, cause: "resume", runner_version: VERSION,
                              request_ref: store.put_blob(@request), **holder, **(kept ? { daemon_refused: kept } : {}))
        if kept
          # A Ctrl-C meanwhile is about to end it.
          stays = "; #{run} stays in this terminal" unless @detach_check&.interrupted?
          say "the daemon could not take #{run} (#{kept})#{stays}"
          interrupt_if_asked!
        else
          say "run #{run} resumed: workflow #{workflow.name}, #{@replay.left} steps from the log" \
              "#{" (in #{@workspace.subdir}/)" unless @workspace.subdir.empty?}#{"; #{detach_hint}" if @terminal}"
        end
        RunContext.new(self, definition).instance_exec(&workflow.block)
        replayed_to_the_end!
        enter(DONE) unless @replay&.done
        finish(Ended.new(cause: "done", reason: nil, rc: 0))
      end
    end

    # wf clean, for a run whose runner never ran its cleanup: the cleanup
    # alone, in the workspace the log records. The caller holds the run's
    # lock. Returns the cleanup.ended payload.
    def clean_up_after(run:, ending:)
      recall(store.events(run), run)
      @run = run
      Executors::Cleanup.new(self).call(ending)
    end

    # One `step` call from the workflow block: record the transition into it,
    # run its executor, and hand the result back to Ruby. An exit the call
    # did not list ends the run blocked; Ruby never sees it. The mux going
    # away under the step unwinds as Gone, which the Ruby cannot rescue.
    def perform(step)
      return perform_live(step) unless @replay

      index = @calls
      entry = @replay.entry(index)
      return perform_live(step) unless entry

      if (why = @replay.mismatch(entry, step))
        diverged!("step :#{step.name} at #{step.location}, but the log entered :#{@replay.name(entry)} at ##{entry["seq"]}" \
                  "#{" (#{why})" unless why == "the name differs"}")
      end
      return replay_left(step, index) if index < @replay.left

      perform_open(step, entry)
    rescue Adapter::Unavailable => e
      raise Gone, e.message
    end

    # Answered from the log: no event, no executor.
    def replay_left(step, index)
      outcome = @replay.outcome(index)
      @calls += 1
      @cutoff = @replay.entry(@calls)&.fetch("seq")
      unless step.handled.include?(outcome[:exit])
        raise Halt, Ended.new(cause: "blocked", reason: "exit_#{outcome[:exit]}", rc: 1)
      end

      result_from(step, outcome)
    end

    # The step the runner died in: its step.entered is already recorded. With
    # an accepted report it is answered like a left step; otherwise nothing in
    # it had started (Resume.prepare checked), so it is performed as usual.
    def perform_open(step, entry)
      cap!(step.name)
      turn = @replay.open_turn
      @replay = @cutoff = nil
      report = projection.report
      outcome = if report && report["step"] == step.name
                  Reported.new(exit: report["exit"], cause_ref: report["id"], turn: report["turn"],
                               text_ref: report["text_ref"])
                elsif turn && %i[agent human fallback].include?(step.kind)
                  executor_for(step).call(step, resume: turn)
                else
                  say_script_again(step, entry) if step.kind == :script
                  executor_for(step).call(step)
                end
      finish_step(step, outcome)
    end

    # An open script step runs again from the start, with the recorded pins:
    # it wrote no result (decision E).
    def say_script_again(step, entry)
      started = store.events(run).select { |e| e["seq"] > entry["seq"] && e["type"] == "script.started" }.last or return

      say "step #{step.name}: the runner died while #{started.dig("payload", "command")} ran; running it again"
    end

    def perform_live(step)
      pause_if_stopping!
      detach_if_asked!
      cap!(step.name)
      enter(step.name, exits: (step.exits unless step.kind == :script), script: step.runner_reports?,
                       fallback: (definition.script(step.by).fallback if step.kind == :fallback))
      note_commit(step.name, "entered")
      say "step #{step.name}"
      finish_step(step, executor_for(step).call(step))
    end

    def finish_step(step, outcome)
      raise Halt, outcome if outcome.is_a?(Ended)

      note_commit(step.name, "reported")
      unless step.handled.include?(outcome.exit)
        raise Halt, Ended.new(cause: "blocked", reason: "exit_#{outcome.exit}", rc: 1)
      end

      result_from(step, outcome)
    end

    def result_from(step, outcome)
      outcome = Reported.new(**outcome) if outcome.is_a?(Hash)
      @last = { step: step.name, exit: outcome.exit, cause_ref: outcome.cause_ref, turn: outcome.turn }
      Result.new(step: step.name.to_sym, exit: outcome.exit.to_sym, text: store.blob(outcome.text_ref),
                 ref: outcome.cause_ref).freeze
    end

    # `halt` from the workflow block: end the run blocked, through the same
    # unwind as a step that ends it.
    def halt!(message)
      if @replay && (entry = @replay.entry(@calls))
        diverged!("the workflow halted (#{message[0, 100]}), but the log entered :#{@replay.name(entry)} at ##{entry["seq"]}")
      end
      raise Halt, Ended.new(cause: "blocked", reason: "halted", message: message[0, 300], rc: 1)
    end

    # The default safety net: a step entered max_step_entries times is not
    # entered again, whatever the workflow's Ruby does.
    def cap!(name)
      cap = limits[:max_step_entries] or return
      return if projection.entered[name] < cap

      raise Halt, Ended.new(cause: "blocked", reason: "step_limit", rc: 1,
                            message: "step #{name} would be entered a #{ordinal(cap + 1)} time (max_step_entries #{cap})")
    end

    # Raises Pause when a stop is requested: at a step boundary, or (with
    # waiting:) in place, from an executor whose step waits on the owner.
    def pause_if_stopping!(waiting: nil)
      request = @stop_check&.request or return

      raise Pause.new(request, waiting: waiting)
    end

    # Raises Detach when the owner asked to detach the run, at the same safe
    # points as pause_if_stopping! and after it: a stop wins over a detach,
    # also where an agent at work keeps the stop waiting.
    def detach_if_asked!(waiting: nil)
      request = @detach_check&.request or return
      return if request[:via] == "key" && !daemon_takes_it?
      return if @stop_check&.request

      # From here on Ctrl-C waits for the handover: one that broke it off
      # would leave the run with nobody holding it. The first one is
      # answered at once.
      @detach_check.hold_interrupts do
        say "waiting for the daemon to answer about #{run}; then #{run} ends or stays in the daemon"
      end
      raise Detach.new(request, waiting: waiting)
    end

    # Ctrl-\ has no wf detach to check the daemon first (cycle detach 08):
    # its refusal prints here, the request is dropped, and the run goes on.
    def daemon_takes_it?
      Wf::Detach.check_daemon!(@env, run)
      true
    rescue Wf::Detach::Refused => e
      @log.puts e.message
      @detach_check.clear!
      false
    end

    # The first ask, on a thread of its own (DetachSignal#on_ask). Ctrl-\
    # pressed while a script runs: the terminal says what wf detach says
    # (slice 04); the run moves at the boundary after the script.
    def asked_to_detach(via)
      return unless via == "key" && run

      script = Views::Daemon.open_script(store.events(run)) or return
      @log.puts Wf::Detach.script_line(run, script)
    end

    # Once this process holds the run again: a Ctrl-C pressed during the
    # handover now ends it, as it ends any terminal run. Interrupts are then
    # still held, so pressing it again can't cut the ending short (but for
    # the cleanup: #clean_up).
    def interrupt_if_asked!
      return unless @detach_check

      raise Interrupt if @detach_check.interrupted?

      @detach_check.free_interrupts
      raise Interrupt if @detach_check.interrupted? # pressed just now
    end

    # True once the run recorded run.detached: its caller leaves Store#hold,
    # then calls #hand_over.
    def detached? = !@detached.nil?

    # After the run's lock is let go: the daemon's resume op for the run,
    # with this runner's herdr env (overview Q2). The op's ok is the daemon
    # child's run.started{cause: resume}. Writes no event: the lock is not
    # held. Clears the request either way, so a later signal is a new
    # attempt. Returns nil once the daemon has the run, else the daemon's
    # error (slice 06: the caller takes the run back, and #resume says so).
    def hand_over
      answer = begin
        Daemon::Client.request(@env, { "op" => "resume", "root" => store.root, "dir" => started_dir, "run" => run,
                                       "env" => handover_env, "recover" => false },
                               timeout: HANDOVER_WAIT)
      rescue StandardError => e # no daemon, or a request that can't be made
        { "ok" => false, "error" => e.message }
      end
      @detach_check.clear!
      @detach_check.interrupts_settled
      if answer["ok"]
        say "#{run} detached to the daemon; this terminal is free"
        return nil
      end

      answer["error"].to_s.delete_prefix("wf: ")
    end

    # TMUX_TMPDIR even when it is not set here (tmux reads empty as unset):
    # the daemon's own names another tmux server than the one the run is on.
    def handover_env = { "TMUX_TMPDIR" => "" }.merge(@env.slice(*Daemon::ENV_KEYS))

    def ordinal(n)
      suffix = (11..13).cover?(n % 100) ? "th" : { 1 => "st", 2 => "nd", 3 => "rd" }.fetch(n % 10, "th")
      "#{n}#{suffix}"
    end

    def limit!(**opts)
      @explicit_turn_timeout ||= opts.key?(:turn_timeout)
      @limits.merge!(opts)
    end

    def turn_timeout_for(step) = step.turn_timeout || limits[:turn_timeout]

    # True when the workflow chose a turn timeout (limits or the step's).
    def turn_timeout_chosen?(step) = @explicit_turn_timeout || !step.turn_timeout.nil?

    # Without agent status a turn ends only by a result or its timeout; say
    # so once, unless the workflow chose a timeout.
    def warn_without_status(step)
      return if status_capable? || turn_timeout_chosen?(step) || @warned_status

      @warned_status = true
      say "warning: #{adapter.name} reports no agent status, so turns end only by a result or turn_timeout " \
          "(#{limits[:turn_timeout]}s); set limits turn_timeout: explicitly to silence this"
    end

    # The code a step ran against, in a run with a worktree: the branch's
    # commit, and base, where the worktree's base: (the main checkout's
    # HEAD, by default) is now, which is what the step's diff is read from.
    # nil without a worktree, or when git cannot say.
    def commit_now
      return unless definition.worktree && @workspace&.base

      { commit: Git.head(@workspace.root), base: Git.resolve(@repo_root, @workspace.base_ref) }
    rescue Git::Error
      nil
    end

    # step.commit: what wf agree replays a step against (cycle
    # hardening-and-promotion 01).
    def note_commit(step_name, at)
      now = commit_now or return

      append("step.commit", step: step_name, at: at, **now)
    end

    def append(type, **payload)
      store.append(run, type: type, author: AUTHOR, payload: payload)
    end

    def blob(text) = store.put_blob(text)

    def say(message) = @log.puts("wf: #{message}")

    # run.started's holder: what kind of process took the run. wf detach and
    # wf show read it to tell the daemon's child from another terminal's
    # runner that took a run as it was handed over. A log from a wf before
    # this, or a runner that was not told, has none.
    def holder = { true => { holder: "terminal" }, false => { holder: "daemon" } }.fetch(@terminal, {})

    # How the owner moves this terminal's run to the daemon (cycle detach 07,
    # 08: the key is Ctrl-\, SIGQUIT).
    def detach_hint = "wf detach #{run}#{" or Ctrl-\\" if @key} moves it to the daemon"

    # While a resume replays, the log only up to the step being answered: what
    # `entries`, the step cap and `shows:` saw the first time.
    def projection
      events = store.events(run)
      events = events.select { |e| e["seq"] < @cutoff } if @cutoff
      Signatures.project(events)
    end

    def status_capable? = adapter.capabilities.include?(:status)

    # One tab per role per run; a later step of the same role reuses it.
    def session_for(agent, step)
      @sessions[agent.name] ||= adopt_session(agent) || launch_session(agent, step)
    end

    # How an agent runs wf: plain `wf` in a tab wf opened, whose env carries
    # the run; an adopted tab may be one herdr restored after a reboot, which
    # starts the agent again without that env, so its commands spell the
    # contract and the wf to run.
    def agent_wf(session)
      return "wf" unless session.adopted

      vars = { "WF_STATE_DIR" => store.root, "WF_RUN" => run, "WF_ROLE" => session.role }
      wf = @wf_bin_dir ? File.join(@wf_bin_dir, "wf") : "wf"
      "env #{vars.map { |k, v| "#{k}=#{Shellwords.escape(v)}" }.join(" ")} #{Shellwords.escape(wf)}"
    end

    # Reads adapter status and records an agent.signaled event on each edge.
    # Returns [status, edge] where edge is the new signal or nil.
    def observe(session)
      status = status_capable? ? adapter.status(session.handle) : :unknown
      return [status, nil] unless %i[idle busy].include?(status) && status != session.signal

      session.signal = status
      append("agent.signaled", role: session.role, signal: status.to_s)
      [status, status]
    end

    def launch_context(role:, step:)
      LaunchContext.new(run: run, role: role, step: step.name, invocation_dir: @invocation_dir,
                        worktree: @workspace.root, repo_root: @repo_root, project: definition.project,
                        inputs: inputs)
    end

    # Callables (launch:, cwd:, run:) are evaluated by the runner, once, and
    # the resolved value is recorded by the caller.
    def resolve_value(value, ctx) = resolve(value, ctx)

    # A script sees the runner's environment plus the wf contract, minus
    # WF_ROLE: a script reports through its exit code, not `wf done`. WF_BASE
    # is this run's (or unset), never one inherited from an enclosing run.
    def script_env(step)
      {
        "WF_STATE_DIR" => store.root, "WF_RUN" => run, "WF_STEP" => step.name, "WF_WORKTREE" => @workspace.root,
        "WF_ROLE" => nil, "WF_BASE" => @workspace.base, "PATH" => [@wf_bin_dir, @env["PATH"]].compact.join(File::PATH_SEPARATOR),
        "WF_DAEMON_RUN" => nil, # this run's id, claimed: a nested wf run picks its own
        Daemon::CHILD_MARK => nil # a nested wf run is a terminal's, not the daemon's child
      }.merge(project_env)
    end

    # What the workflow knows of its project, for its agents and scripts.
    def project_env
      p = definition.project or return {}
      { "WF_PROJECT" => p.name, "WF_BASE_BRANCH" => p.base, "WF_CHECKOUT" => p.checkout,
        "WF_WORKFLOW_DIR" => p.dir }.compact
    end

    # Each completed step's name, exit and result text, oldest first, read
    # from the log (the accepted step.reported events), never kept in memory.
    # With role:, only those that role's session has not been shown
    # (Projection::State#unseen_by), so a reused tab gets no repeats.
    def earlier_steps(role: nil, state: projection)
      (role ? state.unseen_by(role) : state.completed).map do |c|
        { step: c["step"], exit: c["exit"], text: store.blob(c["text_ref"]), path: store.blob_path(c["text_ref"]) }
      end
    end

    # The accepted report with this event id, as a completed entry, or nil:
    # a step the run has left, or the one it is leaving (whose step.entered
    # has not been recorded yet).
    def accepted_report(ref, state: projection)
      return if ref.nil?

      state.completed.find { |c| c["id"] == ref } || (state.report if state.report&.dig("id") == ref)
    end

    # The results a step's shows: names, in that order, shaped like
    # earlier_steps.
    def shown_steps(refs, state: projection)
      refs.map do |ref|
        c = accepted_report(ref, state: state) or raise Error, "shows: #{ref} is not an accepted report in run #{run}"
        { step: c["step"], exit: c["exit"], text: store.blob(c["text_ref"]), path: store.blob_path(c["text_ref"]) }
      end
    end

    def signal_exit(session)
      return if session.signal == :exit

      session.signal = :exit
      append("agent.signaled", role: session.role, signal: "exit")
    end

    private

    # Runs the block that is a whole run and ends the run the way each way out
    # of it says. Returns the process exit code.
    def conclude
      yield
    rescue Halt => h
      finish(h.ended)
    rescue Pause => p
      paused(p)
    rescue Detach => d
      detached(d)
    rescue Gone => g
      left(g)
    rescue Interrupt
      finish(Ended.new(cause: "error", reason: "interrupted", rc: 130))
    rescue StandardError, ScriptError => e
      raise unless @run

      finish(Ended.new(cause: "error", reason: error_reason(e)[0, 300], rc: 2))
    end

    def launch_session(agent, step)
      ctx = launch_context(role: agent.name, step: step)
      command = resolve(agent.launch, ctx)
      raise Error, "agent :#{agent.name}: launch: resolved to an empty command" if command.to_s.strip.empty?

      cwd = File.expand_path(resolve(agent.cwd, ctx) || @workspace.default_cwd, @workspace.default_cwd)
      # Never launch anywhere but the recorded cwd: a terminal given a missing
      # directory may silently start somewhere else (herdr falls back to $HOME).
      raise Error, "agent :#{agent.name}: cwd #{cwd} does not exist" unless Dir.exist?(cwd)
      label = "#{run}/#{agent.name}"
      handle = adapter.launch(command: command, env: agent_env(agent, step, cwd), cwd: cwd, label: label,
                              group: @workspace.group)
      append("session.opened", role: agent.name, command: command, cwd: cwd, mux: mux_kind,
                               window_id: handle.window_id, pane_id: handle.pane_id, label: label, adopted: false)
      say "#{agent.name} launched in tab #{label} (#{handle.window_id})"
      Session.new(role: agent.name, handle: handle, signal: nil)
    end

    # A resumed runner takes over the tab the log last opened for the role,
    # when it is still there and its agent runs or comes back within the
    # restore grace (after a reboot the terminal restores it a few seconds
    # late). The recorded fields are repeated with adopted: true, so the
    # projection keeps what the tab was shown. A lost tab is not adopted: the
    # caller launches a new one.
    def adopt_session(agent)
      return unless @resumed

      opened = store.events(run).select { |e| e["type"] == "session.opened" && e.dig("payload", "role") == agent.name }.last
      return unless opened

      p = opened["payload"]
      window = p["window_id"] || p["tab_id"] # tab_id: a log from before cycle multiplexers
      handle = Adapter::Handle.new(window, p["pane_id"], run)
      adapter.adopt(handle)
      say "waiting for #{agent.name}'s agent in tab #{p["label"]} (up to #{Adapter::RESTORE_GRACE}s)"
      return unless adapter.await_agent(handle, command: p["command"], grace: Adapter::RESTORE_GRACE) == :back

      append("session.opened", role: agent.name, command: p["command"], cwd: p["cwd"], mux: mux_kind,
                               window_id: window, pane_id: p["pane_id"], label: p["label"], adopted: true)
      say "#{agent.name} adopted tab #{p["label"]} (#{window})"
      Session.new(role: agent.name, handle: handle, signal: nil, adopted: true)
    end

    def diverged!(message)
      raise Halt, Ended.new(cause: "blocked", reason: "diverged", message: message[0, 300], rc: 1)
    end

    # The block ended while the log still had steps it had not reached.
    def replayed_to_the_end!
      return unless @replay && (entry = @replay.entry(@calls)) && entry != @replay.done

      diverged!("the workflow ended after #{@calls} #{@calls == 1 ? "step" : "steps"}, " \
                "but the log entered :#{@replay.name(entry)} at ##{entry["seq"]}")
    end

    # Rebuilds what start holds in memory, from the log only (or, after a
    # runner of this process, from it): what recall reads, and the step
    # being left.
    def rebuild(events, run, after = nil)
      after ? take_over(after) : recall(events, run)
      @replay = Replay.new(events)
      @calls = 0
      @cutoff = @replay.entry(0)&.fetch("seq")
      # Only agents use the mux once the run has started, so a run without
      # one resumes while the mux is down (the daemon's recovery, 08).
      bind_again(after) if definition.agents?
      bound = events.find { |e| e["type"] == "workflow.bound" }
      @last = { step: nil, exit: "start", cause_ref: bound["id"], turn: 0 }
    end

    def bind_again(after)
      adapter.bind!.each { |w| say "warning: #{w}" }
    rescue Adapter::Error => e
      raise unless after

      say "warning: #{e.message}"
    end

    def take_over(runner)
      @request = runner.request
      @inputs = runner.inputs
      @workspace = runner.workspace
      @repo_root = runner.repo_root
      @pins = runner.pins
    end

    # The request, inputs, workspace and script pins the log records.
    def recall(events, run)
      first = events.find { |e| e["type"] == "run.started" } or raise Error, "run #{run} has no run.started"
      @request = store.blob(first.dig("payload", "request_ref"))
      @inputs = symbolize(first.dig("payload", "inputs") || {})
      @workspace = rebuild_workspace(events)
      events.select { |e| e["type"] == "script.pinned" }.each do |e|
        @pins[e.dig("payload", "script")] = e.dig("payload", "files").map { |f| { path: f["path"], sha256: f["sha256"] } }
      end
    end

    def rebuild_workspace(events)
      created = events.find { |e| e["type"] == "worktree.created" }
      # Without a worktree only a mux that groups every run (tmux) records one.
      group = events.find { |e| e["type"] == "group.opened" }&.dig("payload", "group_id")
      return Workspace.new(root: @invocation_dir, subdir: "", group: group) unless created

      p = created["payload"]
      @repo_root = Git.toplevel(@invocation_dir)
      subdir = File.realpath(@invocation_dir).delete_prefix(@repo_root.to_s).delete_prefix("/")
      Workspace.new(root: p["path"], subdir: subdir, group: group, base: p["head"], base_ref: p["base"])
    end

    # repo_root: the repository's top level that bind found (wherever in it
    # wf run started); nil for a workflow without a worktree.
    # project: the workflow's ProjectInfo (cycle decoupling-core 03).
    LaunchContext = Struct.new(:run, :role, :step, :invocation_dir, :worktree, :repo_root, :project, :inputs,
                               keyword_init: true)

    # Returns the repo top level when the workflow opts into worktrees.
    def bind
      repo = nil
      if (spec = definition.worktree)
        repo = @repo_root = Git.toplevel(@invocation_dir)
        raise Error, "wf: #{spec.location}: worktree needs a git repository, and #{@invocation_dir} is not in one" unless repo

        @base_ref = base_ref(spec)
        @base_sha = Git.resolve(repo, @base_ref)
        @subdir = File.realpath(@invocation_dir).delete_prefix(repo).delete_prefix("/")
        # A directory the base commit lacks (untracked, ignored, or a project
        # nested in another repo) has no counterpart in the worktree, and the
        # agent would work on the enclosing repo instead.
        unless @subdir.empty? || Git.tracked_dir?(repo, @base_sha, @subdir)
          raise Error, "wf: #{spec.location}: worktree: #{@subdir}/ is not in #{repo} at #{@base_ref} " \
                       "(untracked, ignored, or uncommitted), so the run's worktree would not contain it. " \
                       "Make it its own repository (git init) or commit it first."
        end
      end
      if definition.human? && @owner_key.nil?
        human = definition.collaborator(Projection::OWNER)
        raise Error, "wf: #{human.location}: human :owner needs the owner's key, and there is none. Run: wf owner init"
      end
      adapter.bind!.each { |w| say "warning: #{w}" }
      repo
    end

    # One worktree per run on branch wf/<run>, at <state>/worktrees/<run>. The
    # resolved base commit is recorded; nothing re-resolves it later.
    def open_worktree(repo)
      base = @base_ref
      sha = @base_sha
      branch = "wf/#{run}"
      path = Git.add_worktree(repo, path: File.join(store.root, "worktrees", run), branch: branch, sha: sha)
      append("worktree.created", path: path, branch: branch, base: base, head: sha)
      say "worktree #{path} (branch #{branch} from #{base})"
      group = open_group(path, repo) if adapter.capabilities.include?(:group)
      Workspace.new(root: path, subdir: @subdir, group: group, base: sha, base_ref: base)
    end

    # The workflow's multiplexer kind, as the log records it.
    def mux_kind = definition.mux.kind.to_s

    # A run without a worktree gets a group only from an adapter that groups
    # every run (tmux's session per run, cycle multiplexers D20).
    def run_group
      open_group(File.expand_path(@invocation_dir), nil) if adapter.capabilities.include?(:group) && adapter.group_each_run?
    end

    def open_group(path, repo)
      group = adapter.group(path: path, repo: repo, label: run)
      append("group.opened", mux: mux_kind, group_id: group, path: path, label: run)
      group
    end

    # What a callable worktree base: is given: the run's inputs and project.
    BaseContext = Struct.new(:inputs, :project, :repo_root, keyword_init: true)

    # The ref the worktree starts from: base: as written, or what a callable
    # base: returns for this run's inputs, called once, before any event.
    def base_ref(spec)
      return spec.base unless spec.base.respond_to?(:call)

      ref = begin
        resolve(spec.base, BaseContext.new(inputs: @inputs, project: definition.project, repo_root: @repo_root))
      rescue StandardError => e
        raise Error, "wf: #{spec.location}: worktree base: #{e.class}: #{e.message}"
      end
      return ref if ref.is_a?(String) && !ref.strip.empty?

      raise Error, "wf: #{spec.location}: worktree base: returned #{ref.inspect}, not a ref"
    end

    def symbolize(inputs) = inputs.to_h { |k, v| [k.to_sym, v.to_s.freeze] }.freeze

    # step.entered is the recorded decision: replays read it, never re-run
    # the Ruby. exits is recorded only when it differs from the default, and
    # never for a script, whose result the runner reports itself. script: true
    # marks a script step (fallback: or not), the only kind whose result the
    # runner may report; script: false marks an agent or human step, which
    # never takes one. fallback: names the agent a script declared with
    # fallback: hands the step to when it does not decide it.
    # done has no collaborator, so its step.entered has no script key.
    def enter(to, exits: nil, script: nil, fallback: nil)
      payload = { from: @last[:step], to: to, trigger: @last[:exit], cause_ref: @last[:cause_ref], guards: [],
                  round: 0, turn: @last[:turn] }
      payload[:exits] = exits if exits && exits != DEFAULT_EXITS
      payload[:script] = script unless script.nil?
      payload[:fallback] = fallback if fallback
      append("step.entered", **payload)
    end

    # One executor per collaborator kind.
    def executor_for(step)
      case step.kind
      when :agent then Executors::Agent.new(self)
      when :script then Executors::Script.new(self)
      when :fallback then Executors::Fallback.new(self)
      when :human then Executors::Human.new(self)
      else raise Error, "step #{step.name}: no executor for kind #{step.kind.inspect}"
      end
    end

    # A DSL error already names its line; any other error in the workflow's
    # Ruby gets the innermost frame in workflow.rb or one of its helpers.
    def error_reason(e)
      text = "#{e.class}: #{e.message}"
      return e.message if e.is_a?(DSL::Error)

      loc = e.backtrace_locations&.find { |l| definition.files.include?(l.path) }
      loc ? "#{loc.path}:#{loc.lineno}: #{text}" : text
    end

    # Nothing new starts while a stop is requested: before any event, so the
    # refusal ends nothing.
    def refuse_while_stopping!
      request = @stop_check&.request or return

      raise Error, "wf: wf is stopping#{" (#{request[:why]})" if request[:why]}; nothing new starts until wf daemon start"
    end

    # No run.ended: the run waits, paused, for wf resume.
    def paused(pause)
      why = pause.request[:why]
      append("run.paused", by: "owner", why: why, stop: pause.request[:id], waiting: pause.waiting)
      say "run #{run} paused#{" (#{why})" if why}; wf daemon resume #{run}"
      PAUSED_RC
    end

    # No run.ended and no cleanup: the run goes on in the daemon. Recorded
    # under the lock, just before the runner lets it go (Q3). nil: the exit
    # code is #hand_over's.
    def detached(detach)
      @detached = detach
      append("run.detached", by: detach.request[:by], via: detach.request[:via], step: projection.step,
                             waiting: detach.waiting)
      nil
    end

    # The directory the run started in (run.started's dir), where the
    # daemon's child resumes it.
    def started_dir
      dir = store.events(run).find { |e| e["type"] == "run.started" }&.dig("payload", "dir")
      dir || File.expand_path(@invocation_dir)
    end

    # No run.ended: the run is left running and unheld, as a crash leaves it,
    # for the daemon's recovery or wf resume once the mux is back.
    def left(gone)
      say "#{gone.message}; run #{run} left for recovery (wf resume #{run})"
      LEFT_RC
    end

    def finish(ended)
      clean_up(ended)
      payload = { cause: ended.cause }
      payload[:reason] = ended.reason if ended.reason
      payload[:message] = ended.message if ended.message
      payload[:rc] = ended.rc
      append("run.ended", **payload)
      say "run #{run} ended #{ended.cause}#{" (#{ended.reason})" if ended.reason}"
      ended.rc
    end

    # The workflow's cleanup, after the last step and before run.ended,
    # however the run ends. Not before there is a workspace and a first step:
    # nothing has been set up yet. Its failure never keeps the run from ending as it did.
    def clean_up(ended)
      return unless definition.cleanup && @workspace
      return unless store.events(run).any? { |e| e["type"] == "step.entered" } # before one, nothing is set up
      return if Executors::Cleanup.finished(store.events(run))

      interruptible do
        Executors::Cleanup.new(self).call({ cause: ended.cause, reason: ended.reason, message: ended.message }.compact)
      end
    rescue Interrupt, StandardError => e
      say "cleanup could not be recorded: #{e.class}: #{e.message}"
    end

    # Ctrl-C cuts a cleanup short, also that of a run it ended during a
    # handover (#interrupt_if_asked!).
    def interruptible
      return yield unless @detach_check&.holding_interrupts?

      begin
        @detach_check.free_interrupts
        yield
      ensure
        @detach_check.hold_interrupts
      end
    end

    # Pins every file a declared script's string `run:` names by relative path
    # (bin/test, ./scripts/check.rb), hashed at run start, before any agent
    # works, so a verifier the agent edits is refused rather than trusted.
    # Callable run: values resolve later and are not pinned.
    def pin_scripts
      definition.scripts.each do |s|
        files = Runner.pin_files(s, @workspace.default_cwd, workflow_dir: definition.project&.dir)
        next if files.empty?

        @pins[s.name] = files
        append("script.pinned", script: s.name, files: files)
      end
    end

    def resolve(value, ctx)
      return value unless value.respond_to?(:call)

      value.arity.zero? ? value.call : value.call(ctx)
    end

    # The whitelisted variables, then wf's own over them.
    def agent_env(agent, step, cwd)
      env = @agent_vars.merge(
        "WF_STATE_DIR" => store.root, "WF_RUN" => run, "WF_ROLE" => agent.name,
        "WF_WORKTREE" => @workspace.root, "PATH" => [@wf_bin_dir, @env["PATH"]].compact.join(File::PATH_SEPARATOR),
        "WF_DAEMON_RUN" => nil, # this run's id, claimed: a wf run the agent starts picks its own
        Daemon::CHILD_MARK => nil # a wf run the agent starts is a terminal's, not the daemon's child
      )
      # The recorded worktree.created head; absent for runs without a worktree.
      env["WF_BASE"] = @workspace.base if @workspace.base
      env.merge(project_env)
    end
  end
end
