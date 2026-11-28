# frozen_string_literal: true

require_relative "dsl"

module Wf
  # What a workflow block runs against, at run time. `step` is the one
  # primitive: ask a collaborator, wait for the recorded result, return it.
  # Sequence, loops and branches are plain Ruby. Calls are checked when they
  # run, and errors name the workflow file and line.
  class RunContext
    include DSL::Support

    Error = DSL::Error

    OPTIONS = {
      agent: %i[by prompt exits turn_timeout shows],
      human: %i[by prompt exits shows],
      script: %i[by exits turn_timeout input],
      # A script with fallback: takes what its agent takes, and input:.
      fallback: %i[by prompt exits turn_timeout shows input]
    }.freeze
    EXIT_NAME = /\A[a-z][a-z0-9_]*\z/
    LIMIT_OPTIONS = DEFAULT_LIMITS.keys.freeze

    def initialize(runner, definition)
      @runner = runner
      @definition = definition
      @path = definition.path
      @files = definition.files
    end

    def step(name, **opts)
      loc = location
      name = check_name!("step", name, loc)
      raise Error, "#{loc}: step :#{name}: the name #{name.inspect} is reserved" if RESERVED_STEP_NAMES.include?(name)
      raise Error, "#{loc}: step :#{name}: by: is required" unless opts.key?(:by)

      by = opts[:by].to_s
      who = @definition.collaborator(by) or raise Error, undeclared(name, by, loc)
      kind = who.kind == :script && who.fallback ? :fallback : who.kind
      check_options!("step :#{name}", opts, OPTIONS.fetch(kind), loc)
      if kind != :script && !opts[:prompt].is_a?(String)
        raise Error, "#{loc}: step :#{name}: prompt: must be a string"
      end
      check_duration!("step :#{name}: turn_timeout:", opts[:turn_timeout], loc)
      if opts.key?(:input) && !opts[:input].is_a?(Hash)
        raise Error, "#{loc}: step :#{name}: input: must be a hash, got #{opts[:input].inspect}"
      end

      shows = shows!(name, opts[:shows], loc) if opts.key?(:shows)

      handled = exits!(name, kind, opts.fetch(:exits, [DONE]), loc)
      offered = kind == :script ? handled : (handled + [BLOCKED]).uniq
      @runner.perform(Step.new(name: name, kind: kind, by: by, prompt: opts[:prompt], exits: offered.freeze,
                               handled: handled.freeze, turn_timeout: opts[:turn_timeout], input: opts[:input], shows: shows,
                               location: loc).freeze)
    end

    def require_relative(_name)
      raise Error, "#{location}: require_relative belongs at the top of the file, where trust covers what it loads"
    end

    # The run's named inputs (cycle decoupling-core 04): name (a symbol) => string.
    def inputs = @runner.inputs

    # The project the run is for (ProjectInfo: name, base, checkout, dir).
    def project = @definition.project

    # Ends the run blocked, reason halted, with the author's message.
    def halt(message)
      loc = location
      unless message.is_a?(String) && !message.strip.empty?
        raise Error, "#{loc}: halt: the message must be a non-empty string, got #{message.inspect}"
      end

      @runner.halt!(message)
    end

    # How many times this run has entered the step, counting the current
    # entry; read from the log, so a resumed run counts the same.
    def entries(name)
      loc = location
      name = check_name!("entries", name, loc)
      raise Error, "#{loc}: entries :#{name}: the name #{name.inspect} is reserved" if RESERVED_STEP_NAMES.include?(name)

      @runner.projection.entered[name]
    end

    # Applies from where it is called on.
    def limits(**opts)
      loc = location
      check_options!("limits", opts, LIMIT_OPTIONS, loc)
      opts.each do |k, v|
        if k == :no_result_retries
          raise Error, "#{loc}: limits no_result_retries: must be a non-negative integer" unless v.is_a?(Integer) && v >= 0
        elsif k == :max_step_entries
          unless v.nil? || (v.is_a?(Integer) && v.positive?)
            raise Error, "#{loc}: limits max_step_entries: must be nil or a positive integer, got #{v.inspect}"
          end
        else
          check_duration!("limits #{k}:", v, loc)
        end
      end
      @runner.limit!(**opts)
      nil
    end

    private

    def exits!(name, kind, exits, loc)
      list = Array(exits).map(&:to_s)
      unless list.any? && list.all? { |x| x.match?(EXIT_NAME) }
        raise Error, "#{loc}: step :#{name}: exits: must be a list of lower-case names, got #{exits.inspect}"
      end
      if kind == :script && !(list - SCRIPT_EXITS).empty?
        raise Error, "#{loc}: step :#{name}: a script exits only #{SCRIPT_EXITS[0..-2].join(", ")} or " \
                     "#{SCRIPT_EXITS.last}, got #{(list - SCRIPT_EXITS).join(", ")}"
      end

      list.uniq
    end

    # shows: is a list of Results this run's step returned: each one's ref is
    # an accepted report in this log. Returns their refs.
    def shows!(name, shows, loc)
      ok = shows.is_a?(Array) && shows.all? { |r| r.is_a?(Result) && @runner.accepted_report(r.ref) }
      raise Error, "#{loc}: step :#{name}: shows: must be a list of results that step returned, got #{shows.inspect}" unless ok

      shows.map(&:ref).freeze
    end

    def undeclared(name, by, loc)
      declared = @definition.collaborators.keys.map { |c| ":#{c}" }.join(", ")
      msg = "#{loc}: step :#{name}: by: :#{by} is not a declared collaborator (declared: #{declared.empty? ? "none" : declared})"
      msg += ". Declare scripts at the top of the file: script :name, run: \"<command>\"" if by == "script"
      msg
    end
  end
end
