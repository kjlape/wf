# frozen_string_literal: true

require_relative "definition"
require_relative "duration"

module Wf
  # Evaluates a workflow file into a frozen Definition. Every DSL call records
  # its file and line so validation errors point at the workflow source.
  module DSL
    class Error < StandardError; end

    def self.load(source, path:, digest:)
      top = TopLevel.new(path)
      begin
        top.instance_eval(source, path, 1)
      rescue Error
        raise
      rescue ScriptError, StandardError => e
        raise Error, "#{path}: #{e.class}: #{e.message}"
      end
      top.build(digest: digest, source: source)
    end

    # Shared helpers for the DSL objects.
    module Support
      private

      def location
        loc = caller_locations.find { |l| l.path == @path } || caller_locations(2, 1).first
        Location.new(@path, loc.lineno)
      end

      def check_options!(what, opts, allowed, loc)
        unknown = opts.keys - allowed
        return if unknown.empty?

        raise Error, "#{loc}: #{what}: unknown option#{"s" if unknown.size > 1} " \
                     "#{unknown.map(&:inspect).join(", ")} (allowed: #{allowed.map(&:inspect).join(", ")})"
      end

      def check_name!(what, name, loc)
        return name.to_s if name.is_a?(Symbol) || name.is_a?(String)

        raise Error, "#{loc}: #{what} name must be a symbol, got #{name.inspect}"
      end

      def check_duration!(what, value, loc)
        return value if value.nil? || (value.is_a?(Numeric) && value.positive?)

        raise Error, "#{loc}: #{what} must be a positive number of seconds, got #{value.inspect}"
      end
    end

    class TopLevel
      include Support

      AGENT_OPTIONS = %i[launch cwd prompt_via].freeze
      MUX_KINDS = %i[herdr tmux].freeze

      def initialize(path)
        @path = path
        @agents = {}
        @workflows = {}
        @mux = nil
        @worktree = nil
      end

      def agent(name, **opts)
        loc = location
        name = check_name!("agent", name, loc)
        check_options!("agent :#{name}", opts, AGENT_OPTIONS, loc)
        raise Error, "#{loc}: agent :#{name} is declared twice" if @agents.key?(name)
        raise Error, "#{loc}: agent :#{name}: launch: is required" unless opts.key?(:launch)

        %i[launch cwd].each do |k|
          v = opts[k]
          next if v.nil? && k == :cwd
          next if v.is_a?(String) || v.respond_to?(:call)

          raise Error, "#{loc}: agent :#{name}: #{k}: must be a string or a callable, got #{v.inspect}"
        end
        prompt_via = opts.fetch(:prompt_via, :type)
        unless prompt_via == :type
          raise Error, "#{loc}: agent :#{name}: prompt_via: #{prompt_via.inspect} is not implemented (only :type)"
        end

        @agents[name] = Agent.new(name: name, launch: opts[:launch], cwd: opts[:cwd], prompt_via: prompt_via,
                                  location: loc)
        nil
      end

      def workflow(name, &block)
        loc = location
        name = check_name!("workflow", name, loc)
        raise Error, "#{loc}: workflow :#{name} needs a block" unless block
        raise Error, "#{loc}: workflow :#{name} is declared twice" if @workflows.key?(name)

        builder = WorkflowBuilder.new(@path, name, loc)
        builder.instance_eval(&block)
        @workflows[name] = builder
        nil
      end

      def mux(kind, **opts)
        loc = location
        raise Error, "#{loc}: mux #{kind.inspect} is unknown (known: :herdr, :tmux)" unless MUX_KINDS.include?(kind)

        check_options!("mux #{kind.inspect}", opts, kind == :tmux ? %i[session] : [], loc)
        raise Error, "#{loc}: mux is declared twice" if @mux

        @mux = Mux.new(kind: kind, options: opts.freeze, location: loc)
        nil
      end

      # `worktree` (optionally `worktree base: "main"`): run each run in its own
      # git worktree. The base is resolved to a commit at run start.
      def worktree(**opts)
        loc = location
        check_options!("worktree", opts, %i[base], loc)
        raise Error, "#{loc}: worktree is declared twice" if @worktree

        base = opts.fetch(:base, "HEAD")
        raise Error, "#{loc}: worktree base: must be a non-empty string" unless base.is_a?(String) && !base.empty?

        @worktree = WorktreeSpec.new(base: base, location: loc)
        nil
      end

      def build(digest:, source:)
        workflows = @workflows.transform_values { |b| b.build(@agents) }
        raise Error, "#{@path}: no workflow is declared" if workflows.empty?

        deep_freeze(Definition.new(
          agents: @agents, workflows: workflows,
          mux: @mux || Mux.new(kind: :herdr, options: {}, location: nil), worktree: @worktree,
          digest: digest, source: source, path: @path
        ))
      end

      private

      # Freezes the definition's own structs and containers. Callables and
      # their captured state are left alone.
      def deep_freeze(obj)
        case obj
        when Struct then obj.each { |v| deep_freeze(v) }
        when Hash then obj.each_value { |v| deep_freeze(v) }
        when Array then obj.each { |v| deep_freeze(v) }
        end
        obj.freeze unless obj.respond_to?(:call)
        obj
      end
    end

    class WorkflowBuilder
      include Support

      STEP_OPTIONS = %i[by prompt turn_timeout].freeze
      LIMIT_OPTIONS = DEFAULT_LIMITS.keys.freeze
      AGENT_EXITS = [DONE, BLOCKED].freeze

      def initialize(path, name, loc)
        @path = path
        @name = name
        @loc = loc
        @steps = []
        @limits = {}
      end

      def step(name, **opts)
        loc = location
        name = check_name!("step", name, loc)
        check_options!("step :#{name}", opts, STEP_OPTIONS, loc)
        raise Error, "#{loc}: step :#{name}: the name #{name.inspect} is reserved" if RESERVED_STEP_NAMES.include?(name)
        raise Error, "#{loc}: step :#{name} is declared twice" if @steps.any? { |s| s[:name] == name }
        raise Error, "#{loc}: step :#{name}: by: is required" unless opts.key?(:by)
        raise Error, "#{loc}: step :#{name}: prompt: must be a string" unless opts[:prompt].is_a?(String)

        check_duration!("step :#{name}: turn_timeout:", opts[:turn_timeout], loc)
        @steps << { name: name, by: opts[:by].to_s, prompt: opts[:prompt], turn_timeout: opts[:turn_timeout],
                    location: loc }
        nil
      end

      def limits(**opts)
        loc = location
        check_options!("limits", opts, LIMIT_OPTIONS, loc)
        opts.each do |k, v|
          if k == :no_result_retries
            raise Error, "#{loc}: limits no_result_retries: must be a non-negative integer" unless v.is_a?(Integer) && v >= 0
          else
            check_duration!("limits #{k}:", v, loc)
          end
        end
        @limits.merge!(opts)
        nil
      end

      def build(agents)
        raise Error, "#{@loc}: workflow :#{@name} has no steps" if @steps.empty?

        steps = @steps.each_with_index.map do |s, i|
          unless agents.key?(s[:by])
            raise Error, "#{s[:location]}: step :#{s[:name]}: by: :#{s[:by]} is not a declared agent " \
                         "(declared: #{agents.keys.map { |a| ":#{a}" }.join(", ").then { |l| l.empty? ? "none" : l }})"
          end

          following = @steps[i + 1]
          Step.new(name: s[:name], kind: :agent, by: s[:by], prompt: s[:prompt], turn_timeout: s[:turn_timeout],
                   exits: AGENT_EXITS,
                   edges: [Edge.new(trigger: DONE, target: following ? following[:name] : DONE, guards: []),
                           Edge.new(trigger: BLOCKED, target: BLOCKED, guards: [])],
                   location: s[:location])
        end
        check_graph!(steps)
        Workflow.new(name: @name, steps: steps, limits: DEFAULT_LIMITS.merge(@limits),
                     explicit_turn_timeout: @limits.key?(:turn_timeout), location: @loc)
      end

      private

      def check_graph!(steps)
        by_name = steps.to_h { |s| [s.name, s] }
        steps.each do |s|
          s.edges.each do |e|
            next if [DONE, BLOCKED].include?(e.target) || by_name.key?(e.target)

            raise Error, "#{s.location}: step :#{s.name}: transition #{e.trigger} goes to unknown step :#{e.target}"
          end
        end

        reachable = walk([steps.first.name]) { |n| by_name[n]&.edges&.map(&:target) || [] }
        steps.each do |s|
          next if reachable.include?(s.name)

          raise Error, "#{s.location}: step :#{s.name} is unreachable from the first step :#{steps.first.name}"
        end

        steps.each do |s|
          reach = walk([s.name]) { |n| by_name[n]&.edges&.map(&:target) || [] }
          next if reach.include?(DONE) || reach.include?(BLOCKED)

          raise Error, "#{s.location}: step :#{s.name} has no path to the end of the workflow"
        end
      end

      def walk(start)
        seen = []
        queue = start.dup
        until queue.empty?
          n = queue.shift
          next if seen.include?(n)

          seen << n
          queue.concat(yield(n))
        end
        seen
      end
    end
  end
end
