# frozen_string_literal: true

require "socket"
require "shellwords"
require "digest"
require_relative "projection"
require_relative "render"
require_relative "git"
require_relative "script_runner"
require_relative "executors/agent"
require_relative "executors/script"

module Wf
  # The `wf run` process: binds a workflow, drives its steps, and appends
  # runner-authored events. All state it needs can be rebuilt from the log,
  # except the live adapter handles.
  class Runner
    # What an executor hands back: either a reported exit to transition on,
    # or the end of the run.
    Reported = Struct.new(:exit, :cause_ref, :turn, keyword_init: true)
    Ended = Struct.new(:cause, :reason, :rc, keyword_init: true)
    Session = Struct.new(:role, :handle, :signal, keyword_init: true)

    AUTHOR = "runner"

    class Error < StandardError; end

    # Where a run's agents work: the invocation dir, or the run's worktree.
    # subdir keeps the agent in the same repo-relative directory wf ran from.
    Workspace = Struct.new(:root, :subdir, :group, :base, keyword_init: true) do
      def default_cwd = subdir.empty? ? root : File.join(root, subdir)
    end

    attr_reader :store, :definition, :workflow, :adapter, :clock, :run, :request, :limits, :poll_interval,
                :workspace, :pins, :scripts

    def initialize(store:, definition:, workflow:, adapter:, clock:, ids:, invocation_dir:, wf_bin_dir:,
                   env: ENV.to_h, log: $stderr, poll_interval: 1, scripts: ScriptRunner.new)
      @store = store
      @definition = definition
      @workflow = workflow
      @limits = workflow.limits
      @adapter = adapter
      @clock = clock
      @ids = ids
      @invocation_dir = invocation_dir
      @wf_bin_dir = wf_bin_dir
      @env = env
      @log = log
      @poll_interval = poll_interval
      @sessions = {}
      @scripts = scripts
      @pins = {}
    end

    # Runs to the end and returns the process exit code.
    def start(request)
      @request = request
      repo = bind
      @run = new_run_id
      # The bound source is the blob the digest names; readers load it from there.
      stored = store.put_blob(definition.source)
      raise Error, "workflow source digest mismatch" unless stored == definition.digest

      bound = append("workflow.bound", workflow: workflow.name, digest: definition.digest)
      append("run.started", host: Socket.gethostname, pid: Process.pid, cause: "start", runner_version: VERSION,
                            request_ref: store.put_blob(request))
      @workspace = repo ? open_worktree(repo) : Workspace.new(root: @invocation_dir, subdir: "", group: nil)
      pin_scripts
      step = workflow.first_step
      append("step.entered", from: nil, to: step.name, trigger: "start", cause_ref: bound["id"], guards: [], round: 0,
                             turn: 0)
      say "run #{run} started: workflow #{workflow.name}, step #{step.name}"
      drive(step)
    rescue Interrupt
      finish(Ended.new(cause: "error", reason: "interrupted", rc: 130))
    rescue StandardError => e
      raise unless @run

      finish(Ended.new(cause: "error", reason: "#{e.class}: #{e.message}"[0, 300], rc: 2))
    end

    def append(type, **payload)
      store.append(run, type: type, author: AUTHOR, payload: payload)
    end

    def blob(text) = store.put_blob(text)

    def say(message) = @log.puts("wf: #{message}")

    def projection = Projection.fold(store.events(run), definition)

    def status_capable? = adapter.capabilities.include?(:status)

    # One tab per role per run; a later step of the same role reuses it.
    def session_for(agent, step)
      @sessions[agent.name] ||= begin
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
        append("session.opened", role: agent.name, command: command, cwd: cwd, tab_id: handle.tab_id,
                                 pane_id: handle.pane_id, label: label, adopted: false)
        say "#{agent.name} launched in tab #{label} (#{handle.tab_id})"
        Session.new(role: agent.name, handle: handle, signal: nil)
      end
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
                        worktree: @workspace.root)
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
        "WF_ROLE" => nil, "WF_BASE" => @workspace.base, "PATH" => [@wf_bin_dir, @env["PATH"]].compact.join(File::PATH_SEPARATOR)
      }
    end

    # Each completed step's name, exit and result text, oldest first, read
    # from the log (the accepted step.reported events), never kept in memory.
    def earlier_steps
      projection.completed.map do |c|
        { step: c["step"], exit: c["exit"], text: store.blob(c["text_ref"]), path: store.blob_path(c["text_ref"]) }
      end
    end

    def signal_exit(session)
      return if session.signal == :exit

      session.signal = :exit
      append("agent.signaled", role: session.role, signal: "exit")
    end

    private

    LaunchContext = Struct.new(:run, :role, :step, :invocation_dir, :worktree, keyword_init: true)

    # Returns the repo top level when the workflow opts into worktrees.
    def bind
      repo = nil
      if (spec = definition.worktree)
        repo = Git.toplevel(@invocation_dir)
        raise Error, "wf: #{spec.location}: worktree needs a git repository, and #{@invocation_dir} is not in one" unless repo

        @base_sha = Git.resolve(repo, spec.base)
        @subdir = File.realpath(@invocation_dir).delete_prefix(repo).delete_prefix("/")
        # A directory the base commit lacks (untracked, ignored, or a project
        # nested in another repo) has no counterpart in the worktree, and the
        # agent would work on the enclosing repo instead.
        unless @subdir.empty? || Git.tracked_dir?(repo, @base_sha, @subdir)
          raise Error, "wf: #{spec.location}: worktree: #{@subdir}/ is not in #{repo} at #{spec.base} " \
                       "(untracked, ignored, or uncommitted), so the run's worktree would not contain it. " \
                       "Make it its own repository (git init) or commit it first."
        end
      end
      adapter.bind!.each { |w| say "warning: #{w}" }
      explicit = workflow.explicit_turn_timeout || workflow.steps.any?(&:turn_timeout)
      unless status_capable? || explicit
        say "warning: the adapter reports no agent status, so turns end only by a result or turn_timeout " \
            "(#{limits[:turn_timeout]}s); set limits turn_timeout: explicitly to silence this"
      end
      repo
    end

    # One worktree per run on branch wf/<run>, at <state>/worktrees/<run>. The
    # resolved base commit is recorded; nothing re-resolves it later.
    def open_worktree(repo)
      base = definition.worktree.base
      sha = @base_sha
      branch = "wf/#{run}"
      path = Git.add_worktree(repo, path: File.join(store.root, "worktrees", run), branch: branch, sha: sha)
      append("worktree.created", path: path, branch: branch, base: base, head: sha)
      say "worktree #{path} (branch #{branch} from #{base})"
      group = nil
      if adapter.capabilities.include?(:group)
        group = adapter.group(path: path, repo: repo, label: run)
        append("group.opened", group_id: group, path: path, label: run)
      end
      Workspace.new(root: path, subdir: @subdir, group: group, base: sha)
    end

    def drive(step)
      loop do
        outcome = executor_for(step).call(step)
        return finish(outcome) if outcome.is_a?(Ended)

        edge = step.edges.find { |e| e.trigger == outcome.exit && e.guards.empty? }
        raise Error, "step #{step.name}: no transition for exit #{outcome.exit}" unless edge

        if edge.target == BLOCKED
          return finish(Ended.new(cause: "blocked", reason: "exit_#{outcome.exit}", rc: 1))
        end

        append("step.entered", from: step.name, to: edge.target, trigger: outcome.exit, cause_ref: outcome.cause_ref,
                               guards: [], round: 0, turn: outcome.turn)
        return finish(Ended.new(cause: "done", reason: nil, rc: 0)) if edge.target == DONE

        step = workflow.step(edge.target)
        say "step #{step.name}"
      end
    end

    # Seam: one executor per step kind. Script steps will plug in here.
    def executor_for(step)
      case step.kind
      when :agent then Executors::Agent.new(self)
      when :script then Executors::Script.new(self)
      else raise Error, "step #{step.name}: no executor for kind #{step.kind.inspect}"
      end
    end

    def finish(ended)
      payload = { cause: ended.cause }
      payload[:reason] = ended.reason if ended.reason
      payload[:rc] = ended.rc
      append("run.ended", **payload)
      say "run #{run} ended #{ended.cause}#{" (#{ended.reason})" if ended.reason}"
      ended.rc
    end

    # Pins every file a string `run:` names by relative path (bin/test,
    # ./scripts/check.rb), hashed at run start, before any agent works, so a
    # verifier the agent edits is refused rather than trusted. Callable run:
    # values resolve later and are not pinned.
    def pin_scripts
      workflow.steps.select { |s| s.kind == :script && s.run.is_a?(String) }.each do |s|
        tokens = begin
          Shellwords.split(s.run)
        rescue ArgumentError
          []
        end
        files = tokens.select { |t| t.include?("/") && !t.start_with?("/") }.uniq.filter_map do |t|
          file = File.join(@workspace.default_cwd, t)
          { path: t, sha256: Digest::SHA256.file(file).hexdigest } if File.file?(file)
        end
        next if files.empty?

        @pins[s.name] = files
        append("script.pinned", step: s.name, files: files)
      end
    end

    def resolve(value, ctx)
      return value unless value.respond_to?(:call)

      value.arity.zero? ? value.call : value.call(ctx)
    end

    def agent_env(agent, step, cwd)
      env = {
        "WF_STATE_DIR" => store.root, "WF_RUN" => run, "WF_ROLE" => agent.name, "WF_STEP" => step.name,
        "WF_WORKTREE" => @workspace.root, "PATH" => [@wf_bin_dir, @env["PATH"]].compact.join(File::PATH_SEPARATOR)
      }
      # The recorded worktree.created head; absent for runs without a worktree.
      env["WF_BASE"] = @workspace.base if @workspace.base
      env
    end

    def new_run_id
      10.times do
        id = @ids.next
        return id unless File.exist?(store.events_path(id))
      end
      raise Error, "could not generate an unused run id"
    end
  end
end
