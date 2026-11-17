# frozen_string_literal: true

module Wf
  # Terminal targets of a transition. Step names may not use them.
  DONE = "done"
  BLOCKED = "blocked"
  RESERVED_STEP_NAMES = [DONE, BLOCKED].freeze
  # What an agent step offers unless step.entered records otherwise.
  DEFAULT_EXITS = [DONE, BLOCKED].freeze

  DEFAULT_LIMITS = {
    turn_timeout: 30 * 60,
    no_result_retries: 2,
    start_timeout: 60,
    settle_timeout: 120
  }.freeze

  Location = Struct.new(:path, :line) do
    def to_s = "#{path}:#{line}"
  end

  Agent = Struct.new(:name, :launch, :cwd, :prompt_via, :location, keyword_init: true)

  # One row of a step's transition table. Iteration 1 generates only default
  # (unguarded) edges; evaluation is first match in declaration order.
  Edge = Struct.new(:trigger, :target, :guards, keyword_init: true)

  # kind selects the executor (:agent now; :script later). exits is the
  # declared exit vocabulary that the write path validates against.
  Step = Struct.new(:name, :kind, :by, :prompt, :run, :turn_timeout, :exits, :edges, :location, keyword_init: true)

  # `by: :script` names the script executor, so no agent may be called that.
  SCRIPT = "script"

  Workflow = Struct.new(:name, :steps, :limits, :explicit_turn_timeout, :location, keyword_init: true) do
    def step(name) = steps.find { |s| s.name == name.to_s }
    def first_step = steps.first

    def turn_timeout_for(step) = step.turn_timeout || limits[:turn_timeout]
  end

  Mux = Struct.new(:kind, :options, :location, keyword_init: true)

  # Opt-in: each run gets its own git worktree on branch wf/<run>, from base.
  WorktreeSpec = Struct.new(:base, :location, keyword_init: true)

  Definition = Struct.new(:agents, :workflows, :mux, :worktree, :digest, :source, :path, keyword_init: true) do
    def workflow(name) = workflows[name.to_s]
    def agent(name) = agents[name.to_s]
  end
end
