# frozen_string_literal: true

require_relative "definition"
require_relative "duration"
require_relative "bundle"
require_relative "run_inputs"
require_relative "migrate"

module Wf
  # Evaluates a workflow file's top-level declarations into a frozen
  # Definition. Workflow blocks are kept, not run: the runner runs them
  # against a RunContext. Every declaration records its file and line so
  # errors point at the workflow source.
  module DSL
    class Error < StandardError; end

    # helpers: { bundle key => source } for require_relative (Bundle); bound:
    # the bytes the digest is of, kept as Definition#source.
    def self.load(source, path:, digest:, project: nil, helpers: {}, bound: source)
      top = TopLevel.new(path, project || NO_PROJECT, helpers)
      begin
        top.send(:evaluate, source, path, 1)
      rescue Error
        raise
      rescue ScriptError, StandardError => e
        raise Error, "#{path}: #{e.class}: #{e.message}"
      end
      top.build(digest: digest, source: bound)
    end

    # Shared helpers for the DSL objects.
    module Support
      private

      # The innermost frame in the workflow or one of its helpers (a helper's
      # frames carry its bundle key, the path errors show for it).
      def location
        loc = caller_locations.find { |l| @files.include?(l.path) }
        loc ? Location.new(loc.path, loc.lineno) : Location.new(@path, caller_locations(2, 1).first.lineno)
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

      def initialize(path, project, helpers = {})
        @path = path
        @project = project
        @helpers = helpers
        @files = [path, *helpers.keys].uniq.freeze
        @loaded = {}
        @collaborators = {}
        @workflows = {}
        @mux = nil
        @worktree = nil
        @wf_version = nil
        @cleanup = nil
      end

      # The project this workflow runs for: name, base, checkout, dir.
      attr_reader :project

      # Loads a helper from the bundle the digest covered, never from disk,
      # once, into this file's scope: its constants and DSL calls are the
      # workflow's.
      def require_relative(name)
        from = caller_locations(1, 1).first.path
        key = Bundle.resolve(from, name.to_s)
        source = @helpers[key] or raise Error, "#{from}: require_relative #{name.inspect}: not in the trusted bundle"
        return false if @loaded[key]

        @loaded[key] = true
        evaluate(source, key, 1)
        true
      end

      # Evaluates workflow or helper source on this object. String
      # instance_eval sees its caller's locals, so the arguments are
      # anonymous: a workflow's `project` is the DSL's, and names like
      # source or key are its own, never the loader's.
      private def evaluate(*) = instance_eval(*)

      def agent(name, **opts)
        loc = location
        name = declare!("agent", name, loc)
        check_options!("agent :#{name}", opts, AGENT_OPTIONS, loc)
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

        @collaborators[name] = Agent.new(name: name, launch: opts[:launch], cwd: opts[:cwd], prompt_via: prompt_via,
                                         location: loc)
        nil
      end

      # `human :owner`: the run's owner, who answers with `wf answer`.
      def human(name, **opts)
        loc = location
        name = declare!("human", name, loc)
        check_options!("human :#{name}", opts, [], loc)
        raise Error, "#{loc}: human :#{name}: only human :owner is supported for now" unless name == "owner"

        @collaborators[name] = Human.new(name: name, location: loc)
        nil
      end

      # `script :tests, run: "bin/test"`: a deterministic collaborator. Files
      # a string run: names are pinned at run start.
      def script(name, **opts)
        loc = location
        name = declare!("script", name, loc)
        check_options!("script :#{name}", opts, %i[run fallback], loc)
        unless opts[:run].is_a?(String) || opts[:run].respond_to?(:call)
          raise Error, "#{loc}: script :#{name}: run: must be a command string or a callable"
        end

        fallback = (check_name!("script :#{name}: fallback:", opts[:fallback], loc) if opts.key?(:fallback))
        @collaborators[name] = ScriptSpec.new(name: name, run: opts[:run], fallback: fallback, location: loc)
        nil
      end

      # `cleanup :teardown`: the declared script the runner runs once a run is
      # over, however it ended (cycle mvp-closeout 01). The script may be
      # declared later in the file.
      def cleanup(name)
        loc = location
        raise Error, "#{loc}: cleanup is declared twice" if @cleanup

        @cleanup = Cleanup.new(script: check_name!("cleanup", name, loc), location: loc)
        nil
      end

      # `workflow :update, inputs: [:pr] do ... end`: inputs: names the run
      # inputs the workflow needs; `wf run` and the TUI's start form ask for
      # each one and start no run without it. description: one sentence for
      # the owner, listed by `wf where`, `wf run` and `wf skill run`.
      def workflow(name, **opts, &block)
        loc = location
        name = check_name!("workflow", name, loc)
        check_options!("workflow :#{name}", opts, %i[description inputs], loc)
        raise Error, "#{loc}: workflow :#{name} needs a block" unless block
        raise Error, "#{loc}: workflow :#{name} is declared twice" if @workflows.key?(name)

        inputs = check_inputs!("workflow :#{name}", opts.fetch(:inputs, []), loc)
        description = check_description!("workflow :#{name}", opts[:description], loc) if opts.key?(:description)
        @workflows[name] = Workflow.new(name: name, block: block, inputs: inputs, description: description, location: loc)
        nil
      end

      # `wf_version "0.3.0"`: the wf this workflow is written for. A newer
      # pin is refused; an older one is migrated with `wf migrate`, which
      # reads it without running the workflow, so it takes a string literal.
      def wf_version(version)
        loc = location
        raise Error, "#{loc}: wf_version is declared twice" if @wf_version
        unless version.is_a?(String) && Migrate.version?(version)
          raise Error, "#{loc}: wf_version must be a version string like \"#{VERSION}\", got #{version.inspect}"
        end
        if Gem::Version.new(version) > Gem::Version.new(VERSION)
          raise Error, "#{loc}: wf_version \"#{version}\": this is wf #{VERSION}; install wf #{version} or later"
        end

        @wf_version = version
        nil
      end

      # `mux :herdr` (the default) or `mux :tmux`, optionally with
      # `socket: "name"`, the tmux server `tmux -L name` reaches.
      def mux(kind, **opts)
        loc = location
        raise Error, "#{loc}: mux #{kind.inspect} is unknown (known: :herdr, :tmux)" unless MUX_KINDS.include?(kind)

        if kind == :tmux && opts.key?(:session)
          raise Error, "#{loc}: mux :tmux: session: is gone; each run gets its own tmux session (see wf-migrate)"
        end
        check_options!("mux #{kind.inspect}", opts, kind == :tmux ? %i[socket] : [], loc)
        if opts.key?(:socket) && !(opts[:socket].is_a?(String) && opts[:socket].match?(/\A[A-Za-z0-9_-]+\z/))
          raise Error, "#{loc}: mux :tmux: socket: must be a non-empty name of letters, digits, _ and -, " \
                       "got #{opts[:socket].inspect}"
        end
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
        unless (base.is_a?(String) && !base.empty?) || base.respond_to?(:call)
          raise Error, "#{loc}: worktree base: must be a non-empty string or a callable"
        end

        @worktree = WorktreeSpec.new(base: base, location: loc)
        nil
      end

      def build(digest:, source:)
        raise Error, "#{@path}: no workflow is declared" if @workflows.empty?

        check_fallbacks!
        check_cleanup!

        deep_freeze(Definition.new(
          collaborators: @collaborators, workflows: @workflows,
          mux: @mux || Mux.new(kind: :herdr, options: {}, location: nil), worktree: @worktree,
          digest: digest, source: source, path: @path, files: @files, project: @project, wf_version: @wf_version,
          cleanup: @cleanup
        ))
      end

      private

      # A fallback names an agent declared anywhere in the file.
      def check_fallbacks!
        @collaborators.each_value do |c|
          next unless c.kind == :script && c.fallback
          next if @collaborators[c.fallback]&.kind == :agent

          raise Error, "#{c.location}: script :#{c.name}: fallback: :#{c.fallback} is not a declared agent"
        end
      end

      def check_cleanup!
        c = @cleanup or return
        script = @collaborators[c.script]
        raise Error, "#{c.location}: cleanup: :#{c.script} is not a declared script" unless script&.kind == :script
        return unless script.fallback

        raise Error, "#{c.location}: cleanup: :#{c.script} has a fallback:, and a cleanup has no agent to hand it to"
      end

      def check_description!(what, description, loc)
        unless description.is_a?(String) && !description.strip.empty?
          raise Error, "#{loc}: #{what}: description: must be a non-empty string, got #{description.inspect}"
        end

        description.strip
      end

      def check_inputs!(what, inputs, loc)
        raise Error, "#{loc}: #{what}: inputs: must be a list of names, got #{inputs.inspect}" unless inputs.is_a?(Array)

        inputs.each_with_object([]) do |i, seen|
          unless (i.is_a?(Symbol) || i.is_a?(String)) && i.to_s.match?(RunInputs::NAME)
            raise Error, "#{loc}: #{what}: inputs: #{i.inspect} is not a lower-case name"
          end
          raise Error, "#{loc}: #{what}: inputs: #{i} is declared twice" if seen.include?(i.to_s)

          seen << i.to_s
        end
      end

      # Agents, humans and scripts share one namespace: a step names one by:.
      def declare!(what, name, loc)
        name = check_name!(what, name, loc)
        if (other = @collaborators[name])
          raise Error, "#{loc}: #{what} :#{name}: :#{name} is already declared (#{other.kind}, #{other.location})"
        end

        name
      end

      # Freezes the definition's own structs and containers. Callables (and
      # workflow blocks) and their captured state are left alone.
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
  end
end
