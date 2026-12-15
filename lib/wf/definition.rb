# frozen_string_literal: true

module Wf
  # Terminal step names: a run ends in one of these. Step names may not use them.
  DONE = "done"
  BLOCKED = "blocked"
  RESERVED_STEP_NAMES = [DONE, BLOCKED].freeze
  # What an agent step offers unless step.entered records otherwise.
  DEFAULT_EXITS = [DONE, BLOCKED].freeze
  # Exit code 0 -> done, 2 -> escalate, anything else -> failed.
  SCRIPT_EXITS = [DONE, "escalate", "failed"].freeze

  DEFAULT_LIMITS = {
    turn_timeout: 30 * 60,
    no_result_retries: 2,
    start_timeout: 60,
    settle_timeout: 120,
    # How many times one run may enter one step; nil turns the cap off.
    max_step_entries: 5
  }.freeze

  Location = Struct.new(:path, :line) do
    def to_s = "#{path}:#{line}"
  end

  # Collaborators: everything a step can be performed `by:`. They are
  # declared at the top of workflow.rb, because the runner needs them before
  # the workflow block runs (to launch, pin, or bind a key).
  Agent = Struct.new(:name, :launch, :cwd, :prompt_via, :location, keyword_init: true) do
    def kind = :agent
  end

  Human = Struct.new(:name, :location, keyword_init: true) do
    def kind = :human
  end

  # fallback: the agent a script hands the step to when it does not decide
  # it (cycle hardening-and-promotion 02), or nil.
  ScriptSpec = Struct.new(:name, :run, :fallback, :location, keyword_init: true) do
    def kind = :script
  end

  # One `step` call, made at run time. exits is what the step offers (an agent
  # or human is always offered blocked too); handled is what the workflow's
  # Ruby asked to have returned. Anything else ends the run blocked.
  # shows: the refs of the Results the turn's ## Earlier steps lists, or nil
  # for the default (cycle prompt-shaping 03). kind is the collaborator's,
  # or :fallback for a script declared with fallback:.
  Step = Struct.new(:name, :kind, :by, :prompt, :exits, :handled, :turn_timeout, :input, :shows, :location,
                    keyword_init: true) do
    # A script step, with or without a fallback: the runner may report its result.
    def runner_reports? = %i[script fallback].include?(kind)
  end

  # What `step` returns to the workflow's Ruby. ref is the id of the accepted
  # step.reported it was read from, so `shows:` and a script's input: can
  # name that exact report; equality ignores it.
  Result = Struct.new(:step, :exit, :text, :ref, keyword_init: true) do
    def ==(other) = other.is_a?(Result) && [step, exit, text] == [other.step, other.exit, other.text]
    alias_method :eql?, :==
    def hash = [Result, step, exit, text].hash
  end

  # The block is kept unevaluated; the runner runs it. inputs: the names of
  # the run inputs it needs (strings, in declared order). description: one
  # sentence saying what it does for the owner, or nil. It is listed by
  # `wf where`, `wf run` and `wf skill run`; nothing else reads it.
  Workflow = Struct.new(:name, :block, :inputs, :description, :location, keyword_init: true) do
    # "name  description (inputs: a, b)": the workflow in a list; a missing
    # description or no inputs leaves that part out.
    def summary
      head = description ? "#{name}  #{description}" : name
      inputs.empty? ? head : "#{head} (inputs: #{inputs.join(", ")})"
    end

    # The declared inputs that given (name => value, as RunInputs parses
    # them) leaves out or blank.
    def missing_inputs(given) = inputs.select { |i| given[i].to_s.strip.empty? }
  end

  Mux = Struct.new(:kind, :options, :location, keyword_init: true)

  # Opt-in: each run gets its own git worktree on branch wf/<run>, from base.
  WorktreeSpec = Struct.new(:base, :location, keyword_init: true)

  # The declared script that runs once a run is over (cycle mvp-closeout 01).
  Cleanup = Struct.new(:script, :location, keyword_init: true)

  # What a workflow knows of its project (cycle decoupling-core 03): its name,
  # base branch, main checkout and the workflow's own directory. Any of them
  # is nil when wf could not say (a workflow loaded outside a project).
  ProjectInfo = Struct.new(:name, :base, :checkout, :dir, keyword_init: true)
  NO_PROJECT = ProjectInfo.new.freeze

  # files: the workflow's path and its helpers' bundle keys, the paths its
  # frames carry, so errors can name the file a line is in. wf_version: the
  # wf version the workflow pins (`wf_version "0.3.0"`), or nil. cleanup: its
  # Cleanup, or nil.
  Definition = Struct.new(:collaborators, :workflows, :mux, :worktree, :digest, :source, :path, :files, :project,
                          :wf_version, :cleanup, keyword_init: true) do
    def workflow(name) = workflows[name.to_s]
    def collaborator(name) = collaborators[name.to_s]
    def agent(name) = of_kind(:agent)[name.to_s]
    def script(name) = of_kind(:script)[name.to_s]
    def scripts = of_kind(:script).values
    def human? = collaborators.each_value.any? { |c| c.kind == :human }
    def agents? = collaborators.each_value.any? { |c| c.kind == :agent }

    private

    def of_kind(kind) = collaborators.select { |_, c| c.kind == kind }
  end
end
