# frozen_string_literal: true

require "json"
require "fileutils"
require_relative "detach"

module Wf
  # `wf <command>`. Each command returns a process exit code.
  class CLI
    USAGE = (<<~TEXT + Daemon::Command::USAGE.gsub(/^/, "  ") + Hooks::Command::USAGE.gsub(/^/, "  ")).freeze
      usage:
        wf run <workflow> [--input k=v]... [--background] <request>
                                                    run a workflow from the project's workflow.rb
                                                    (--background: in the daemon; the shell returns)
        wf where                                    the project, workflow, state and base wf uses here
        wf skill [install]                          the stub skill for coding agents, pointing at the
                                                    two below (install: all three, where Claude Code
                                                    finds skills)
        wf skill onboard [install]                  the onboarding skill: write a project's workflow
        wf skill run [install]                      the skill for using wf here, listing this
                                                    project's workflows and their inputs
        wf migrate [<from> [<to>]]                  the steps for moving a workflow from one wf version
                                                    to a later one (from: its wf_version; to: this wf),
                                                    as a skill for a coding agent
        wf resume <run> [--background]              carry on a run whose runner died (stale)
        wf detach <run>                             move a run a terminal holds into the daemon
        wf trust <digest>                           trust a workflow.rb digest
        wf done [text]                              (agent) report success for the current step
        wf blocked [text]                           (agent) report the step cannot proceed
        wf post step.reported exit=<exit> [text]    (agent) the generic write path
        wf ask [--option "<label>[: <why>]"]... [text]
                                                    (agent) ask the owner without ending the step;
                                                    2 to 4 options to pick from, or none
        wf answer [--run <id>] <exit> [text]        (owner) answer the run's open owner step
        wf reply [--run <id>] [--pick <n|label>] [text]
                                                    (owner) answer an agent's open question;
                                                    --pick one of its options, the text a note
        wf dismiss <run> [text]                     (owner) take a blocked run out of the inbox
        wf owner init                               create the owner's signing key
        wf inbox                                    list what needs the owner (exit 1 if anything)
        wf tui                                      the owner's terminal UI (q quits)
        wf status [run]                             show the latest (or named) run
        wf show [run] [ref]                         a run's steps, sessions and event tail; or one blob
        wf events [run]                             dump a run's event log
        wf agree <step> <script> [--accept <run>/<step> <why>]
                                                    replay a candidate fallback script against the
                                                    step's recorded results (exit 1 on a disagreement)
        wf clean [--dry-run] | wf clean --force <run>
                                                    remove ended runs' worktrees, branches and tabs
        wf self-update [--to <version>]             install the latest (or a named) release of wf
                                                    beside this one ($WF_RELEASES: where releases are)
    TEXT

    BIN_DIR = File.expand_path("../../exe", __dir__)

    def self.start(argv, **opts) = new(**opts).call(argv)

    # adapter: the mux wf clean closes tabs through (herdr unless injected).
    # hooks_bundled: where wf hooks looks for wf's own adapters.
    def initialize(env: ENV.to_h, cwd: Dir.pwd, stdin: $stdin, out: $stdout, err: $stderr, clock: Clock.new,
                   adapter: nil, hooks_bundled: Hooks::BUNDLED)
      @adapter = adapter
      @hooks_bundled = hooks_bundled
      @env = env
      @cwd = cwd
      @stdin = stdin
      @out = out
      @err = err
      @clock = clock
    end

    def call(argv)
      cmd, *args = argv
      case cmd
      when "run" then run(args)
      when "where" then where
      when "skill" then skill(args)
      when "migrate" then migrate(args)
      when "resume" then resume(args)
      when "detach" then detach(args)
      when "trust" then trust(args)
      when "done", "blocked" then write_path(["step.reported", "exit=#{cmd}", *args])
      when "post" then write_path(args)
      when "ask" then WritePath.new(env: @env, clock: @clock).ask(args, stdin: @stdin, out: @out, err: @err)
      when "reply" then Reply.new(env: @env, cwd: @cwd, clock: @clock).call(args, stdin: @stdin, out: @out, err: @err)
      when "answer" then Answer.new(env: @env, cwd: @cwd, clock: @clock).call(args, stdin: @stdin, out: @out, err: @err)
      when "dismiss" then dismiss(args)
      when "owner" then owner(args)
      when "inbox" then inbox
      when "tui" then tui
      when "status" then status(args)
      when "show" then show(args)
      when "events" then events(args)
      when "clean" then clean(args)
      when "agree" then agree(args)
      when "self-update" then self_update(args)
      when "daemon" then Daemon::Command.new(env: @env, cwd: @cwd, out: @out, err: @err, clock: @clock, bin_dir: bin_dir).call(args)
      when "hooks" then Hooks::Command.new(env: @env, out: @out, err: @err, clock: @clock, bundled: @hooks_bundled).call(args)
      when "version", "--version", "-v" then @out.puts(Wf.version_line) || 0
      when nil, "help", "-h", "--help" then @out.puts(USAGE) || 0
      else
        @err.puts "wf: unknown command #{cmd.inspect}\n#{USAGE}"
        64
      end
    # A malformed config.toml is one line for every command, not a backtrace.
    rescue Config::Error => e
      @err.puts e.message
      1
    end

    private

    def trust_store = Trust.from_env(@env)

    # Where the wf that agents and scripts run is: the installed shim's
    # directory (bin/install sets WF_BIN_DIR), else this checkout's exe/.
    def bin_dir = @env["WF_BIN_DIR"].to_s.empty? ? BIN_DIR : @env["WF_BIN_DIR"]
    def project = @project ||= Project.resolve(cwd: @cwd, env: @env)

    SKILL_USAGE = "usage: wf skill [onboard|run] [install]"

    # `wf skill`: the stub; `wf skill onboard` the onboarding skill; `wf skill
    # run` how to use wf here, listing this project's workflows. `install`
    # writes them (all three, or the one named) to $CLAUDE_CONFIG_DIR/skills
    # (default ~/.claude/skills).
    def skill(args)
      which = { "onboard" => [Skills::ONBOARD], "run" => [Skills::RUN] }[args.first]
      rest = which ? args.drop(1) : args
      return skill_usage unless [[], ["install"]].include?(rest)

      skills = Skills.new(env: @env, project: project, trust: trust_store)
      return @out.print(skills.text(which ? which.first : Skills::STUB)) || 0 if rest.empty?

      (which || Skills::ALL).each do |s|
        @out.puts "installed #{s.name} (wf #{VERSION}) to #{Config.tilde(skills.install(s), @env)}"
      end
      0
    end

    def skill_usage
      @err.puts SKILL_USAGE
      64
    end

    # `wf self-update [--to <version>]` (SelfUpdate).
    def self_update(args)
      to = case args
           in [] then nil
           in ["--to", /\A\d+(\.\d+)*\z/ => v] then v
           else
             @err.puts "usage: wf self-update [--to <version>]"
             return 64
           end
      @out.puts SelfUpdate.for_running(@env).call(to: to)
      0
    rescue SelfUpdate::Error, Install::Failed => e
      @err.puts e.message
      1
    end

    MIGRATE_USAGE = "usage: wf migrate [<from> [<to>]]  (from: the workflow's wf_version; to: wf #{VERSION})"

    # `wf migrate [<from> [<to>]]`: the migration skill (Migrate.skill).
    # from defaults to the project's workflow's pin, to to this wf.
    def migrate(args)
      if args.size > 2
        @err.puts MIGRATE_USAGE
        return 64
      end

      from, to = args
      from ||= Migrate.pin(Bundle.read(project.workflow_path!).main) or
        raise Migrate::Error, "wf: #{project.display(project.workflow_path!)} has no wf_version; say where it starts: wf migrate <from>"
      @out.print(Migrate.skill(from, to || VERSION))
      0
    rescue Migrate::Error => e
      @err.puts "#{e.message}\n#{MIGRATE_USAGE}"
      64
    rescue Project::NoWorkflow, Config::Error, DSL::Error => e
      @err.puts e.message
      1
    end

    # wf where's wf line: the pin and what it means for this wf.
    def pin_note(pin)
      return ["not pinned", "wf_version \"#{VERSION}\" pins it"] unless pin
      return [pin, "pinned; newer than this wf #{VERSION}"] if Gem::Version.new(pin) > Gem::Version.new(VERSION)
      return [pin, "pinned; wf migrate prints the steps to #{VERSION}"] if Migrate.behind?(pin)

      [pin, "pinned; up to date"]
    end

    # `wf where`: what wf will use here. Exit 1 when there is no workflow.
    def where
      p = project
      line = ->(label, value, note = nil) { @out.puts "#{label.ljust(10)}#{value}#{"  (#{note})" if note}" }
      line.("project", p.name, p.name_source)
      if (path = p.workflow_path)
        bundle = Bundle.read(path)
        trusted = trust_store.trusted?(bundle.digest) ? "trusted" : "not trusted: wf trust #{bundle.digest}"
        trusted += "; covers #{bundle.files.join(", ")}" if bundle.files.size > 1
        line.("workflow", p.display(path), "#{p.workflow_place == :external ? "external" : "in the repository"}, #{trusted}")
        line.("wf", *pin_note(Migrate.pin(bundle.main)))
        workflow_lines(path, bundle, line)
      else
        line.("workflow", "none")
      end
      line.("state", p.display(p.state_root), p.state_source)
      line.("base", p.base || "none", p.base_source || "not a git repository")
      return 0 if p.workflow_path

      @err.puts p.no_workflow_message
      1
    rescue Config::Error, DSL::Error => e
      @err.puts e.message
      1
    end

    # The workflows `wf where` lists, once the file is trusted (it is loaded
    # to read them): "workflows  name  (description; inputs: a, b)".
    def workflow_lines(path, bundle, line)
      return unless trust_store.trusted?(bundle.digest)

      definition = Loader.load_file(path, trust: trust_store, project: project.info)
      definition.workflows.values.each_with_index do |w, i|
        note = [w.description, ("inputs: #{w.inputs.join(", ")}" unless w.inputs.empty?)].compact.join("; ")
        line.(i.zero? ? "workflows" : "", w.name, (note unless note.empty?))
      end
    rescue StandardError, ScriptError => e
      line.("workflows", "not listed", e.message.lines.first.to_s.strip)
    end

    # The project's workflows for a usage message, or nil when they can't be
    # read (no workflow.rb, not trusted, a load error): the usage stands alone.
    def loaded_definition
      Loader.load_file(project.workflow_path!, trust: trust_store, project: project.info)
    rescue StandardError, ScriptError
      nil
    end

    # What `wf run` says when it names no workflow, or one that is not declared:
    # one line each, before the refusal (the daemon reports a child's last line).
    def list_workflows(definition)
      @err.puts "workflows:"
      definition.workflows.each_value { |w| @err.puts "  #{w.summary}" }
    end

    def store = Store.new(project.state_root, clock: @clock)

    def run(args)
      name, *rest = args
      background, rest = background_flag(rest)
      inputs, words = RunInputs.parse_args(rest)
      request = words.join(" ")
      if name.nil? || request.strip.empty?
        listed = loaded_definition
        list_workflows(listed) if listed
        @err.puts "usage: wf run <workflow> [--input name=value]... <request>"
        return 64
      end

      definition = Loader.load_file(project.workflow_path!, trust: trust_store, project: project.info, expect: expected_digest)
      workflow = definition.workflow(name)
      unless workflow
        list_workflows(definition)
        @err.puts "wf: no workflow :#{name} in workflow.rb (declared: #{definition.workflows.keys.join(", ")})"
        return 1
      end
      if (pin = definition.wf_version) && Migrate.behind?(pin)
        @err.puts "wf: #{File.basename(definition.path)} is pinned to wf #{pin}; wf migrate prints the steps to #{VERSION}"
      end
      unless (missing = workflow.missing_inputs(inputs)).empty?
        @err.puts "wf: workflow :#{name} needs #{missing.map { |i| "#{RunInputs::FLAG} #{i}=<value>" }.join(" ")}\n" \
                  "usage: wf run <workflow> [--input name=value]... <request>"
        return 64
      end

      typed = { dir: @cwd, workflow: name, request: request, inputs: inputs, digest: definition.digest }
      return run_in_daemon(workflow.name.to_s, inputs, request, typed) if background

      on_list { |list| list.turn_away(**typed) } if terminal?
      st = store
      Projects.new(@env).note(project)
      detach = detach_signal.install
      runner = Runner.new(store: st, definition: definition, workflow: workflow,
                          adapter: @adapter || adapter_for(definition.mux),
                          clock: @clock, invocation_dir: @cwd, wf_bin_dir: bin_dir, env: @env, log: @err,
                          owner_key: definition.human? ? OwnerKey.load(OwnerKey.dir(@env)) : nil,
                          stop_check: Daemon::StopFlag.new(@env), detach_check: detach,
                          terminal: terminal?, key: key?, agent_env: project.config.agent_env)
      taken = take_off_list(typed)
      started = -> { taken&.settle("withdrawn") }
      # Claimed before the run's first event; the run holds its lock until it
      # ends, or until it is detached (handed over once the lock is let go).
      rc = st.claim_run(run_ids, detach: terminal?) do |id|
        runner.start(request, run: id, inputs: inputs, waiting: waiting_run, on_started: started)
      end
      handed_over(st, runner, rc, detach)
    rescue RunInputs::Error => e
      @err.puts "#{e.message}\nusage: wf run <workflow> [--input name=value]... <request>"
      64
    rescue Loader::Untrusted => e
      @err.puts e.message
      wait_for_trust(e.bundle, workflow: name, request: request, inputs: inputs)
      1
    rescue Waiting::Already => e
      @err.puts already_started(e.request, e.run["run"])
      1
    rescue Store::Error, DSL::Error, Adapter::Error, Runner::Error, Git::Error, OwnerKey::Error, Loader::Changed, Waiting::Error,
           Daemon::Client::Down, Project::NoWorkflow, Config::Error, NotImplementedError => e
      @err.puts e.message
      1
    ensure
      taken&.settle("waiting") # it didn't get as far as starting
      detach&.restore
    end

    # The code the daemon was told to start this run with (Waiting::Start), or
    # nil. Nothing the run starts sees it.
    def expected_digest
      ENV.delete(Daemon::EXPECT_DIGEST)
      digest = @env[Daemon::EXPECT_DIGEST].to_s
      digest unless digest.empty?
    end

    # The waiting run (Waiting.id) the daemon was told this one is, or nil.
    def waiting_run
      ENV.delete(Daemon::WAITING_RUN)
      id = @env[Daemon::WAITING_RUN].to_s
      id if id.match?(Waiting::FULL_ID)
    end

    # A run that waits for its workflow to be trusted, and was typed by hand
    # before it started by itself: it isn't to start as well, so when it can't
    # be taken off the list, it isn't run. It's off the list once it has
    # started (Waiting::Taken). The daemon's child started for the
    # waiting run (Waiting::Start) is that run. A daemon's child is never
    # turned away: it may be the run that trusting the workflow started, and
    # whoever typed one was asked before it.
    def take_off_list(typed)
      on_list { |list| list.take(turn_away: terminal?, **typed) } unless expected_digest
    end

    def on_list
      yield Waiting.new(@env, clock: @clock)
    rescue SystemCallError => e
      raise Waiting::Error, "wf: #{e.message}"
    end

    # The same run typed again after trusting its workflow started it, the
    # first time. run: its id, nil while it's still being started.
    def already_started(request, run)
      run &&= "#{run}#{Stores::SEP}#{request["project"]}" unless Projects.same_root?(request["root"], project.state_root)
      "wf: this run already started when the workflow was trusted#{": #{run}" if run}. " \
        "Run the same command once more to start another"
    end

    # What became of a refused run (Waiting#keep), with %s the hooks that
    # send trust requests.
    REFUSED = {
      asked: "wf: or approve it in %s, where a request is on its way. Either way, this run then starts by itself in the background",
      added: "wf: or approve it in %s, where this run is being added to the waiting request. " \
             "Either way, it then starts by itself in the background",
      waiting: "wf: this run is already waiting for that; it starts by itself in the background " \
               "once the workflow is trusted, here or in %s",
      declined: "wf: this run was declined in %s. To run it, trust the workflow, then run it again",
      full: "wf: #{Waiting::MAX} runs are already waiting for this workflow to be trusted, so this one is not added. " \
            "Run it again once it is",
      limit: "wf: #{Waiting::SENT} trust requests were sent for this project in the last day, so this run is not sent. " \
             "Trust the workflow, then run it again",
      too_long: "wf: this run's request is too long to show in %s, so it is not waiting there. " \
                "Trust the workflow, then run it again"
    }.freeze
    NOTHING_SENT = "wf: the daemon is not running, and nothing is sent or started until it is: wf daemon start"

    # Keeps a run refused because its workflow isn't trusted, and says so, if
    # some hook sends trust requests. The refusal was said first, and whatever
    # goes wrong here leaves it at that.
    def wait_for_trust(bundle, workflow:, request:, inputs:)
      *names, last = project.config.hooks.select { |h| h.sends.include?("trust") }.map(&:name)
      return unless bundle && last && OwnerKey.load(OwnerKey.dir(@env))

      asked_by = { "role" => @env["WF_ROLE"], "run" => @env["WF_RUN"] } unless @env["WF_ROLE"].to_s.empty?
      kept = Waiting.new(@env, clock: @clock)
                    .keep(root: project.state_root, project: project.name, dir: @cwd, workflow: workflow, request: request,
                          inputs: inputs, bundle: bundle, branch: Git.branch(@cwd), asked_by: asked_by)
      @err.puts format(REFUSED.fetch(kept), [names.join(", "), last].reject(&:empty?).join(" or "))
      return unless %i[asked added waiting].include?(kept)

      Projects.new(@env).note(project)
      @err.puts NOTHING_SENT unless Daemon.lock_held?(Daemon::Paths.new(@env).lock)
    rescue StandardError
      nil
    end

    # wf run or wf resume in the owner's terminal, not as the daemon's child.
    # Asked once: the daemon may exit before the run does.
    def terminal?
      @terminal = !Daemon.child?(@env) if @terminal.nil?
      @terminal
    end

    # Ctrl-\ (SIGQUIT) detaches the run (cycle detach 08): a terminal runner
    # on a tty only, so a daemon child keeps SIGQUIT's default.
    def key? = terminal? && @stdin.respond_to?(:tty?) && @stdin.tty?

    # The runner's detach request: a daemon child's is deaf, and its lock
    # doesn't advertise detach (wf detach signals no such runner).
    def detach_signal = DetachSignal.new(DetachSignal.signals(key: key?), deaf: !terminal?)

    # [--background given?, the rest]: the flag may come anywhere among the
    # leading --input flags, before the request's words.
    def background_flag(args)
      rest = args.dup
      found = false
      i = 0
      while i < rest.size
        if rest[i] == "--background"
          rest.delete_at(i)
          found = true
        elsif rest[i] == RunInputs::FLAG
          i += 2
        elsif rest[i].start_with?("#{RunInputs::FLAG}=")
          i += 1
        else
          break
        end
      end
      [found, rest]
    end

    # The ids a new run is claimed from: exactly WF_DAEMON_RUN when the daemon
    # picked it (cycle daemon D1), else random ones.
    def run_ids
      id = @env["WF_DAEMON_RUN"].to_s
      return RunIds.new if id.empty?

      given = false
      Object.new.tap do |ids|
        ids.define_singleton_method(:next) do
          raise Store::Error, "wf: run id #{id} is already taken" if given

          given = true
          id
        end
      end
    end

    DAEMON_DOWN = "wf: the daemon is not running; wf daemon start (or wf daemon install), or run without --background"

    # `wf run --background`: after wf run's own checks, the daemon starts it.
    # typed: the run, as Waiting knows it.
    def run_in_daemon(workflow, inputs, request, typed)
      answer = on_list do |list|
        list.hand_over(**typed) do
          daemon_request("op" => "start", "root" => project.state_root, "dir" => @cwd, "workflow" => workflow,
                         "inputs" => inputs, "request" => request, "env" => @env.slice(*Daemon::ENV_KEYS))
        end
      end
      return 1 unless answer

      Projects.new(@env).note(project)
      run = answer["run"]
      @out.puts "wf: #{run} started in the daemon (#{answer["project"]}, #{workflow})"
      @out.puts "wf: follow it with: wf show #{run}#{Stores::SEP}#{answer["project"]}, or wf tui"
      0
    end

    # The daemon's answer when it is ok; else says why and returns nil. Raises
    # Daemon::Client::Down when it doesn't answer.
    def daemon_request(request)
      return @err.puts(DAEMON_DOWN) unless Daemon.lock_held?(Daemon::Paths.new(@env).lock)

      answer = Daemon::Client.request(@env, request)
      return answer if answer["ok"]

      @err.puts answer["error"]
    end

    # Takes a stale run's lock and carries it on from its log. Every refusal
    # (Resume.prepare) comes before the lock and writes no event.
    def resume(args)
      background = args.include?("--background")
      recover = args.include?("--recover") # the daemon's recovery (cycle daemon 08); not in USAGE
      args -= ["--background", "--recover"]
      run = args.first
      if args.size != 1 || run.to_s.empty?
        @err.puts "usage: wf resume <run> [--background]"
        return 64
      end
      return resume_in_daemon(run) if background
      return resume_there(run) if run.include?(Stores::SEP)

      st = store
      Projects.new(@env).note(project)
      plan = Resume.prepare(store: st, run: run, trust: trust_store, cwd: @cwd, project: project.info,
                            load_key: -> { OwnerKey.load(OwnerKey.dir(@env)) })
      detach = detach_signal.install
      runner = resume_runner(st, plan, detach)
      rc = st.hold_run(run, detach: terminal?) { runner.resume(run: run, recover: recover) }
      handed_over(st, runner, rc, detach)
    rescue Resume::Refused, Store::Error, Loader::Untrusted, DSL::Error, Adapter::Error, Runner::Error, Git::Error,
           OwnerKey::Error, NotImplementedError => e
      # While a stop is requested the refusal may be the stop's (the
      # runner's refuse_while_stopping!): nothing is recorded, as
      # Recovery#refused records nothing then.
      Daemon::Recovery.not_resumed!(st, run, e.message) if recover && st && Daemon::StopFlag.new(@env).request.nil?
      @err.puts e.message
      1
    ensure
      detach&.restore
    end

    def resume_runner(st, plan, detach, adapter: @adapter || adapter_for(plan.definition.mux))
      Runner.new(store: st, definition: plan.definition, workflow: plan.workflow, adapter: adapter, clock: @clock, invocation_dir: @cwd,
                 wf_bin_dir: bin_dir, env: @env, log: @err, owner_key: plan.owner_key,
                 stop_check: Daemon::StopFlag.new(@env), detach_check: detach, terminal: terminal?, key: key?,
                 agent_env: project.config.agent_env)
    end

    # rc, unless the runner detached the run: then the daemon takes it, or
    # (slice 06) this process takes it back and carries it on as wf resume
    # does, until it ends, pauses or a later detach is taken. A run another
    # runner took meanwhile is left to it. One that can't be kept (it ended
    # meanwhile, or its log can't be read or written) says why, and, when it
    # is left with nobody holding it, how to go on.
    def handed_over(st, runner, rc, detach)
      while runner.detached?
        kept = runner.hand_over or return 0
        run = runner.run
        return held_by_another(run) if st.live?(run)

        before = runner
        runner = resume_runner(st, take_back(st, before), detach, adapter: before.adapter)
        rc = st.hold_run(run, detach: terminal?) { runner.resume(run: run, kept: kept, after: before) }
      end
      rc
    rescue Store::Locked
      held_by_another(run)
    rescue StandardError => e
      return held_by_another(run) if run && st.live?(run)

      @err.puts e.message
      @err.puts Detach.gone_line(run) if run && !ended?(st, run)
      1
    end

    # How this process carries on a run the daemon could not take: as wf
    # resume would, with the workflow's source loaded afresh; where wf resume
    # would refuse (the source no longer trusted, the owner's key gone, git
    # failing), with what the runner that let it go still has loaded, as it
    # was driving the run a moment ago. Raises for a run that has ended.
    def take_back(st, runner)
      Resume.prepare(store: st, run: runner.run, trust: trust_store, cwd: @cwd, project: project.info,
                     load_key: -> { OwnerKey.load(OwnerKey.dir(@env)) })
    rescue StandardError, ScriptError
      raise if ended?(st, runner.run) || st.live?(runner.run)

      Resume::Plan.new(definition: runner.definition, workflow: runner.workflow, owner_key: runner.owner_key)
    end

    # Whether the run's log says it is over; an unreadable log does not.
    def ended?(st, run)
      ![:running, :paused].include?(Signatures.project(st.events(run)).state)
    rescue Store::Error, SystemCallError
      false
    end

    def held_by_another(run)
      @err.puts "wf: #{run} is now held by another runner"
      0
    end

    # Another project's run: `wf resume <run>` as if run in that project, from
    # the directory the run started in, on the root that holds it.
    def resume_there(qrun)
      t = Resume.target(stores, qrun)
      CLI.new(env: @env.merge("WF_STATE_DIR" => t.store.root), cwd: t.dir, stdin: @stdin, out: @out, err: @err,
              clock: @clock, adapter: @adapter).call(["resume", t.run])
    rescue Resume::Refused, Store::Error => e
      @err.puts e.message
      1
    end

    # `wf resume <run> --background`: wf resume's checks, as the TUI makes
    # them (tui_resume), then the daemon resumes it from the directory the
    # run started in, on the root that holds it.
    def resume_in_daemon(qrun)
      ss = stores
      t = Resume.target(ss, qrun, fallback: ss.root_for(qrun).home ? @cwd : nil)
      env = @env.merge("WF_STATE_DIR" => t.store.root)
      Resume.prepare(store: t.store, run: t.run, trust: trust_store, cwd: t.dir,
                     project: Project.resolve(cwd: t.dir, env: env).info,
                     load_key: -> { OwnerKey.load(OwnerKey.dir(@env)) })
      return 1 unless daemon_request("op" => "resume", "root" => t.store.root, "dir" => t.dir, "run" => t.run,
                                     "env" => @env.slice(*Daemon::ENV_KEYS), "recover" => false)

      @out.puts "wf: #{qrun} resumed in the daemon"
      0
    rescue Resume::Refused, Store::Error, Loader::Untrusted, DSL::Error, Git::Error, OwnerKey::Error,
           Daemon::Client::Down, Project::NoWorkflow, Config::Error => e
      @err.puts e.message
      1
    end

    # `wf detach <run>`: Detach's refusals, each one line and exit 1; else
    # the runner is asked, and the move waited for (Detach.move). Ctrl-C
    # exits 130, and says the run still moves once the runner was asked.
    def detach(args)
      unless args.size == 1 && !args.first.to_s.empty?
        @err.puts "usage: wf detach <run>"
        return 64
      end
      qrun = args.first
      st, run = Detach.locate(store: -> { store }, stores: -> { stores }, qrun: qrun)
      pid = Detach.check!(store: st, run: run, shown: qrun, env: @env)
      lines = Detach.move(store: st, run: run, shown: qrun, env: @env, pid: pid)
      lines.each { |l| @out.puts l }
      0
    rescue Detach::Refused, Resume::Refused, Store::Error => e
      @err.puts e.message
      1
    rescue Detach::StoppedWaiting => e
      @err.puts e.message
      130
    rescue Interrupt
      130
    end

    def adapter_for(mux)
      Muxes.build(mux.kind, env: @env, invocation_dir: @cwd, options: mux.options)
    rescue Adapter::Error => e
      raise Adapter::Error, e.message.sub(/\Awf: /, "wf: #{mux.location}: ")
    end

    # `wf dismiss <run> [text]`: parsing, the WF_ROLE refusal and key loading;
    # Actions::Dismiss does the checks and the append.
    def dismiss(args)
      run, *words = args
      result = if @env["WF_ROLE"].to_s != ""
                 Actions::Dismiss::Rejected.new(WritePath::ENV_MISSING,
                                                "wf: wf dismiss is for the owner, not an agent (WF_ROLE is set).\n" \
                                                "wf: nothing was recorded.")
               else
                 key = begin
                   OwnerKey.load(OwnerKey.dir(@env))
                 rescue OwnerKey::Error => e
                   return @err.puts(e.message) || WritePath::ENV_MISSING
                 end
                 st, local = begin
                   locate(run)
                 rescue Store::Error => e
                   return @err.puts("#{e.message}\nwf: nothing was recorded.") || WritePath::BAD_STATE
                 end
                 Actions::Dismiss.call(store: st, run: local, text: words.join(" "), key: key)
               end
      return @err.puts(result.message) || result.code if result.is_a?(Actions::Dismiss::Rejected)

      @out.puts result.event["id"]
      WritePath::OK
    end

    def owner(args)
      unless args == ["init"]
        @err.puts "usage: wf owner init"
        return 64
      end

      key = OwnerKey.init!(OwnerKey.dir(@env))
      @out.puts "wf: owner key #{key.key_id} created in #{OwnerKey.dir(@env)}"
      0
    rescue OwnerKey::Error => e
      @err.puts e.message
      1
    end

    def trust(args)
      digest = args.first.to_s
      unless digest.match?(Trust::DIGEST)
        @err.puts "usage: wf trust <sha256 digest of workflow.rb>"
        return 64
      end

      trust_store.trust!(digest, note: "trusted #{@clock.now.iso8601} from #{@cwd}")
      @out.puts "wf: trusted #{digest}"
      start_waiting(digest)
      0
    end

    # Starts the runs that waited for this code to be trusted, and says what
    # became of each. The trust itself worked, whatever goes wrong here.
    def start_waiting(digest)
      outcomes = Waiting::Start.new(@env, clock: @clock, run_env: @env.slice(*Daemon::ENV_KEYS)).call(digest)
      Waiting::Start.lines(outcomes).each { |line| @out.puts line }
    rescue StandardError => e
      @err.puts e.message
    end

    def write_path(args)
      WritePath.new(env: @env, clock: @clock).call(args, stdin: @stdin, out: @out, err: @err)
    end

    # [store, run] for a run as the inbox names it (<run>@<project> for
    # another project's), this project's latest without one.
    def resolve_run(args)
      st, run = locate(args.first)
      run ||= st.latest_run
      unless run && File.exist?(st.events_path(run))
        @err.puts run ? "wf: no run #{args.first || run} in #{st.root}" : "wf: no runs in #{st.root}"
        return nil
      end
      [st, run]
    rescue Store::Error => e
      @err.puts e.message
      nil
    end

    def locate(run) = Stores.locate(project, run, env: @env, clock: @clock)

    AGREE_USAGE = "usage: wf agree <step> <script> [--accept <run>/<step> <why>]"

    # `wf agree`: the report, and with --accept, one disagreement accepted
    # with its reason first (cycle hardening-and-promotion 03).
    def agree(args)
      step, script, flag, key, *why = args
      if step.nil? || script.nil? || (flag && flag != "--accept") || (flag && key.nil?)
        @err.puts AGREE_USAGE
        return 64
      end
      if flag && why.join(" ").strip.empty?
        @err.puts "wf agree: --accept #{key} needs a reason: wf agree #{step} #{script} --accept #{key} \"<why>\""
        return 64
      end

      repo = Git.main_worktree(@cwd) or raise Agree::Error, "wf agree: #{@cwd} is not in a git repository"
      report = Agree.new(store: store, repo: repo, step: step, script: File.expand_path(script, @cwd), label: script,
                         env: @env, wf_bin_dir: bin_dir)
      list = report.entries
      replayed = report.replay(list)
      if flag
        hit = replayed.find { |r| r.entry.key == key }
        unless hit&.outcome == :disagree
          @err.puts "wf agree: #{key} is not a disagreement in this report; nothing was accepted"
          return 1
        end
        report.accept!(key, why.join(" "))
      end
      text, ok = report.render(list, replayed)
      @out.print text
      ok ? 0 : 1
    rescue Agree::Error, Git::Error, Store::Error => e
      @err.puts e.message
      1
    end

    def clean(args)
      dry_run = args.delete("--dry-run")
      force = args.first == "--force" && args.size == 2 ? args.last : nil
      unless args.empty? || force
        @err.puts "usage: wf clean [--dry-run] | wf clean --force <run>"
        return 64
      end

      st = store
      Clean.new(store: st, repo: clean_repo(st), resolver: mux_resolver, out: @out, err: @err,
                cleanup: late_cleanup(@cwd, @err))
           .call(force: force, dry_run: !!dry_run)
    rescue Git::Error, Store::Error => e
      @err.puts e.message
      1
    end

    # y on a stale run: the refusals `wf resume` would give come back at once as
    # the notice; otherwise the daemon resumes it while it runs (cycle daemon
    # 12), else `wf resume <run>` starts in its own tab.
    # The tab resumes from the directory the run started in (Resume.target),
    # with WF_STATE_DIR naming the root that holds it, whatever the TUI's own.
    def tui_resume(stores, qrun)
      t = Resume.target(stores, qrun, fallback: stores.root_for(qrun).home ? @cwd : nil)
      env = @env.merge("WF_STATE_DIR" => t.store.root)
      Resume.prepare(store: t.store, run: t.run, trust: trust_store, cwd: t.dir,
                     project: Project.resolve(cwd: t.dir, env: env).info,
                     load_key: -> { OwnerKey.load(OwnerKey.dir(@env)) })
      if Daemon::Client.running?(@env)
        return Tui::StartRun.resume_via_daemon(run: t.run, root: t.store.root, cwd: t.dir, env: @env)
      end

      Tui::StartRun.resume(run: t.run, cwd: t.dir, env: env, adapter: tui_adapter, bin: bin_dir,
                           agent_env: project.config.agent_env)
    rescue Resume::Refused, Store::Error, Loader::Untrusted, DSL::Error, Git::Error, OwnerKey::Error => e
      Tui::StartRun::Rejected.new(message: e.message)
    end

    # The TUI's y on a paused run: `wf daemon resume <run>`'s path (cycle
    # daemon 10), so it resumes only in the daemon. The run is looked up in
    # its own root alone, so a plain id of this project's is not ambiguous.
    def tui_resume_paused(stores, run)
      require_relative "daemon/commands/resume"
      resume = Daemon::Commands::Resume
      resume.ready!(@env)
      root = stores.root_for(run).dup.tap { |r| r.home = false }
      _, local = stores.route(run)
      resume.resume(Stores.new([root]), "#{local}#{Stores::SEP}#{root.name}", env: @env)
      Tui::StartRun::ResumeOk.new(run: run, tab: nil)
    rescue Daemon::Commands::Resume::Refused, Store::Error => e
      Tui::StartRun::Rejected.new(message: e.message)
    end

    # The TUI's y on D (cycle detach 10): `wf detach <run>` from bin_dir, as
    # the owner would type it here, so it is recorded as via: command. Its
    # first line is the notice: the run moved, it moves after a script, or
    # why not. It may wait up to about 30 s (Detach::WAIT).
    def tui_detach(qrun)
      require "open3"
      out, err, st = Open3.capture3(@env, File.join(bin_dir, "wf"), "detach", qrun, chdir: @cwd, in: File::NULL,
                                                                                    unsetenv_others: true)
      lines = (st.success? ? out : err + out).lines.map(&:strip).reject(&:empty?)
      lines.first || "wf: wf detach #{qrun} failed (exit #{st.exitstatus})"
    rescue SystemCallError => e
      "wf: cannot run wf detach: #{e.message}"
    end

    # The TUI's S: starts a stop of every run on the machine (cycle daemon
    # 09's first half) and returns at once; kills stay in the shell.
    def tui_stop(why)
      s = Daemon::Stopping.begin(@env, why: why, clock: @clock)
      s.release
      return "the daemon did not stop (#{s.daemon["error"]})" if s.daemon && !s.daemon["ok"]

      "stopping#{" (#{why})" if why}: every run pauses at its next step"
    rescue SystemCallError => e
      "wf: cannot stop: #{e.message}"
    end

    # The TUI's top line, asked on every poll: the stop under way (the
    # daemon's, else the request's) with the machine's live runs still to
    # pause, the daemon's wf when it is not this one, the runs it holds
    # (#daemon_held), so the rest are marked in a terminal, and what the inbox
    # hooks' states say.
    def tui_machine
      status = Daemon::Stopping.daemon_status(@env)
      stop = status&.dig("stopping") || Daemon::StopFlag.new(@env).request&.transform_keys(&:to_s)
      Tui::App::Machine.new(stopping: !stop.nil?, why: stop&.dig("why"),
                            to_pause: stop ? Stores.machine(env: @env, clock: @clock).live_runs.size : 0,
                            version: tui_daemon_version(status), held: daemon_held(status), **tui_hooks)
    rescue Store::Error
      nil
    end

    # The [root, run] pairs the daemon holds, from its status answer, as
    # Views.in_terminal? takes them: none when it is not running (status
    # nil), and nil when it is but did not answer, so nothing is marked.
    def daemon_held(status)
      return status.fetch("held", []).to_set { |h| [h["root"], h["run"]] } if status

      Set.new unless Daemon.lock_held?(Daemon::Paths.new(@env).lock)
    end

    # The failing hooks' names and every hook's ignored replies, oldest first,
    # each with its run as the inbox names it.
    # The TUI never fails on hooks, so whatever is wrong with a state file
    # it reads as empty; a config error leaves ignored nil (unknown).
    def tui_hooks
      states = Config.load(@env).hooks.to_h { |h| [h.name, tui_hook_state(h.name)] }
      projects = nil # read once, and only for a reply to name
      ignored = states.values.flat_map do |s|
        Array(s.ignored).grep(Hash).map do |i|
          i.merge("run" => tui_ignored_run(projects ||= stores, s, i["key"].to_s))
        end
      end
      { hooks_failing: states.select { |_, s| s.error }.keys, ignored: ignored.sort_by { |i| i["at"].to_s } }
    rescue StandardError
      { hooks_failing: [], ignored: nil }
    end

    def tui_hook_state(name)
      Hooks::State.read(name, @env)
    rescue StandardError
      Hooks::State.new({})
    end

    # key is <run>:<seq>@<project>, the project labeled as the machine's roots
    # are; which root it is, its item says. Unplaced, the run keeps that label.
    def tui_ignored_run(projects, state, key)
      item = state.items[key] if state.items.is_a?(Hash)
      root = item["root"] if item.is_a?(Hash)
      projects.run_at(root, key[/\A[^:]*/]) || Hooks.run_of(key)
    end

    # The daemon's wf when it is not this one, else nil: slice 11's
    # Daemon::Version.other (daemon.json) where it is loaded, else the
    # status answer's version.
    def tui_daemon_version(status)
      return Daemon::Version.other(@env) if defined?(Daemon::Version)

      version = status&.dig("version")
      version if version && version != VERSION
    end

    # The TUI's n: in the daemon while it runs (cycle daemon 12), else in a
    # tab of the TUI's host mux: herdr's, or inside tmux a window of the
    # TUI's session (cycle multiplexers 09).
    def tui_start(workflow, request)
      if Daemon::Client.running?(@env)
        return Tui::StartRun.via_daemon(workflow: workflow, request: request, cwd: @cwd, env: @env,
                                        root: project.state_root)
      end

      Tui::StartRun.call(workflow: workflow, request: request, cwd: @cwd, env: @env, adapter: tui_adapter, bin: bin_dir,
                         agent_env: project.config.agent_env)
    end

    # The workflow file `wf run` would load here (a path that does not exist
    # when there is none, so the TUI offers nothing to start or trust).
    def tui_workflow = project.workflow_path || project.candidates.first

    # The TUI's own mux (Muxes.host): tmux inside tmux, else herdr.
    def tui_adapter = @tui_adapter ||= @adapter || Muxes.host(@env, invocation_dir: @cwd)

    # The repository a run's worktree belongs to: dir's (the project's
    # checkout), else the state root's.
    def clean_repo(st, dir = @cwd) = Git.main_worktree(dir) || Git.main_worktree(st.root)

    # ->(mux) { adapter } for a run's recorded mux ({kind:, socket:}, from
    # Muxes.of_run), each built once per resolver; an injected adapter (tests)
    # answers for every mux.
    def mux_resolver
      return ->(_mux) { @adapter } if @adapter

      built = {}
      lambda do |mux|
        built[mux] ||= Muxes.build(mux[:kind], env: @env, invocation_dir: @cwd, options: { socket: mux[:socket] })
      end
    end

    # The TUI's c: one run, as wf clean cleans it, never --force.
    def tui_clean(stores, qrun)
      st, run = stores.route(qrun)
      root = stores.root_for(qrun)
      dir = root.home ? @cwd : root.checkout.to_s
      # The TUI owns the terminal: the cleanup's progress lines go nowhere.
      Clean.line(store: st, repo: clean_repo(st, dir), resolver: mux_resolver, run: run,
                 cleanup: late_cleanup(dir, StringIO.new))
    rescue Git::Error => e
      "#{run}: failed: #{e.message}"
    end

    # What wf clean runs a run's due cleanup with; dir: the run's project.
    def late_cleanup(dir, log)
      LateCleanup.new(env: @env, cwd: dir, trust: trust_store, clock: @clock, log: log, wf_bin_dir: bin_dir)
    end

    def events(args)
      st, run = resolve_run(args)
      return 1 unless run

      st.events(run).each { |e| @out.puts JSON.generate(e) }
      0
    end

    # Every project's root on this machine (Stores), this one's runs unlabeled.
    def stores = Stores.for(project, env: @env, clock: @clock)

    def inbox
      key_id = OwnerKey.load(OwnerKey.dir(@env))&.key_id
      held = daemon_held(Daemon::Stopping.daemon_status(@env))
      entries = Views::Inbox.build(stores, owner_key_id: key_id, now: @clock.now, held: held)
      @out.print Views::Inbox.render(entries, owner_key_id: key_id, now: @clock.now)
      entries.empty? ? 0 : 1
    rescue Store::Error, OwnerKey::Error => e
      @err.puts "wf: #{e.message}"
      2
    end

    # Refuses before touching the terminal when there is no owner key. The TUI
    # gem is required only here, so the other commands never load it.
    def tui
      key = OwnerKey.load(OwnerKey.dir(@env))
      unless key
        @err.puts "wf: no owner key; run: wf owner init"
        return 64
      end

      require_relative "tui"
      st = stores
      Tui.start(store: st, owner_key_id: key.key_id, key: key, stdin: @stdin, out: @out, err: @err, clock: @clock,
                env: @env, clean: ->(run) { tui_clean(st, run) }, trust: trust_store,
                workflow: tui_workflow,
                workflows: -> { Tui::StartRun.workflows(tui_workflow, trust_store, project: project.info) },
                start: ->(workflow, request) { tui_start(workflow, request) },
                adapter: tui_adapter, resolver: mux_resolver, resume: ->(run) { tui_resume(st, run) },
                paused: ->(run) { tui_resume_paused(st, run) }, stop: ->(why) { tui_stop(why) },
                daemon: -> { tui_machine }, detach: ->(run) { tui_detach(run) },
                waiting: Tui::WaitingRuns.new(@env, clock: @clock))
    rescue OwnerKey::Error => e
      @err.puts e.message
      1
    end

    # `wf show [run]` renders the run view; `wf show <run> <ref>` prints one
    # blob of that run in full, by any *_ref in its log or a unique prefix.
    def show(args)
      if args.size > 2
        @err.puts "usage: wf show [run] [ref]"
        return 64
      end
      st, run = resolve_run(args)
      return 1 unless run

      if (prefix = args[1])
        @out.print st.blob(Views::Run.find_ref(st.events(run), prefix, run: run))
      else
        @out.print Views::Run.render(Views::Run.build(st, run: run, now: @clock.now))
      end
      0
    rescue Views::Run::RefError => e
      @err.puts e.message
      1
    rescue Store::Error => e
      @err.puts "wf: cannot show run #{run}: #{e.message}"
      1
    end

    def status(args)
      st, run = resolve_run(args)
      return 1 unless run

      events = st.events(run)
      s = Signatures.project(events)
      live = s.running? && st.live?(run)
      @out.puts "run:      #{run} (workflow #{s.workflow})"
      @out.puts "state:    #{s.state}#{" (no live runner)" if s.running? && !live}"
      @out.puts "step:     #{s.step}"
      @out.puts "turns:    #{s.turns}"
      @out.puts "worktree: #{s.worktree[:path]} (#{s.worktree[:branch]} from #{s.worktree[:head][0, 12]})" if s.worktree
      @out.puts "blocked:  #{Views.blocked(s.blocked_reason, s.halt_message)}" if s.blocked_reason
      (asked = Views.asked(st, s.question)) && @out.puts(asked)
      mux = s.mux&.dig(:kind) || "herdr" # a log from before cycle multiplexers is herdr's
      s.sessions.each do |role, sess|
        @out.puts "session:  #{role} #{mux} window #{sess[:window_id]} pane #{sess[:pane_id]} status #{sess[:status] || "-"}"
      end
      if s.result
        text = st.blob(s.result)
        @out.puts "result:   #{text.lines.first(5).join.rstrip}#{" …" if text.lines.size > 5}"
      end
      s.anomalies.each { |a| @out.puts "anomaly:  ##{a[:seq]} #{a[:type]} by #{a[:author]}: #{a[:reason]}" }
      0
    rescue Store::Error => e
      @err.puts "wf: cannot project run #{run}: #{e.message}"
      1
    end
  end
end
