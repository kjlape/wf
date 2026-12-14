# frozen_string_literal: true

require "digest"
require_relative "config"
require_relative "git"
require_relative "subprocess"
require_relative "definition"

module Wf
  # The project wf is run in, resolved from the directory and the owner's
  # config (cycle decoupling-core 01): its name, where its workflow is (in the
  # repository, or in an external workflows repository), where its state
  # lives, and its base branch. Outside a git repository it is the directory,
  # as wf always treated it.
  class Project
    class NoWorkflow < StandardError; end

    WORKFLOW = "workflow.rb"
    DOT_WF = ".wf"

    attr_reader :cwd, :toplevel, :checkout, :name, :name_source, :base, :base_source, :state_root, :state_source,
                :config, :env

    def self.resolve(cwd:, env:) = new(cwd: cwd, env: env)

    # $XDG_STATE_HOME/wf: where per-project roots, trust and the project list live.
    def self.state_home(env)
      base = env["XDG_STATE_HOME"]
      base = File.join(Config.home(env), ".local", "state") if base.nil? || base.empty?
      File.join(base, "wf")
    end

    def initialize(cwd:, env:)
      @cwd = File.expand_path(cwd)
      @env = env
      @config = Config.load(env)
      @toplevel = Git.toplevel(@cwd)
      @checkout = (@toplevel && Git.main_worktree(@toplevel)) || @toplevel
      name!
      base!
      state!
    end

    def git? = !@toplevel.nil?

    # Where wf looks for the workflow, first match wins: the run directory,
    # the repository's top level, then each external workflows repository.
    def candidates
      here = [File.join(@cwd, WORKFLOW)]
      here << File.join(@toplevel, WORKFLOW) if @toplevel && @toplevel != @cwd
      here + external_candidates
    end

    def external_candidates
      return [] unless git?

      @config.workflow_repos.map { |r| File.join(r, *@name.split("/"), WORKFLOW) }
    end

    # The workflow file wf will load, or nil when there is none.
    def workflow_path = @workflow_path ||= candidates.find { |c| File.file?(c) }

    def workflow_path!
      workflow_path or raise NoWorkflow, no_workflow_message
    end

    # :repository or :external (nil without a workflow).
    def workflow_place
      return unless workflow_path

      external_candidates.include?(workflow_path) ? :external : :repository
    end

    def workflow_dir = workflow_path && File.dirname(workflow_path)

    # What the workflow is told of its project (Definition#project).
    def info = ProjectInfo.new(name: @name, base: @base, checkout: @checkout || @cwd, dir: workflow_dir).freeze

    def no_workflow_message
      places = candidates.map { |c| "  #{c}" }.join("\n")
      "wf: no workflow for #{@name}. wf looked in:\n#{places}\n" \
        "To write one with a coding agent, run: wf skill onboard (or wf skill onboard install)"
    end

    # A path for people to read: relative under the run directory, ~ under home.
    def display(path)
      return "./#{path.delete_prefix("#{@cwd}/")}" if path.start_with?("#{@cwd}/")

      Config.tilde(path, @env)
    end

    private

    def name!
      url = origin_url
      if url && (from_url = name_from_url(url))
        @name = from_url
        @name_source = "from origin, #{url}"
      else
        @name = safe(File.basename(@checkout || @cwd))
        @name_source = git? ? "no remote: named after its directory" : "not a git repository: named after its directory"
      end
    end

    # owner/name from the last two path parts of a remote URL.
    def name_from_url(url)
      path = url.sub(%r{\A[a-z+]+://[^/]+}, "").sub(/\A[^@\/]+@[^:]+:/, "").sub(%r{/+\z}, "").delete_suffix(".git")
      parts = path.split(%r{[/:]}).reject(&:empty?).last(2).map { |p| safe(p) }
      parts.empty? ? nil : parts.join("/")
    end

    def safe(part) = part.gsub(/[^A-Za-z0-9._-]/, "_").sub(/\A\.+/, "_")

    def base!
      return @base = @base_source = nil unless git?

      origin = git("symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD")&.strip
      if origin && !origin.empty?
        @base = origin.delete_prefix("origin/")
        @base_source = "origin's default branch"
      else
        @base = git("symbolic-ref", "--quiet", "--short", "HEAD")&.strip || "HEAD"
        @base_source = remote? ? "the checked-out branch; origin has no default branch here" : "the checked-out branch; no remote"
      end
    end

    def remote? = !origin_url.nil?

    # origin's URL, or nil without one (or outside git).
    def origin_url
      return @origin_url if defined?(@origin_url)

      url = git? ? git("config", "--get", "remote.origin.url")&.strip : nil
      @origin_url = url.to_s.empty? ? nil : url
    end

    # WF_STATE_DIR; an existing .wf/ (in the run directory, as before, or at
    # the repository's top level); else one root per project under the
    # user's state directory, tagged with its main checkout (checkout_tag) so
    # two repositories with one name, or two clones of one origin, never
    # share a root, while linked worktrees of one repository do.
    def state!
      dir = @env["WF_STATE_DIR"]
      if dir && !dir.empty?
        @state_root = File.expand_path(dir, @cwd)
        @state_source = "WF_STATE_DIR"
        return
      end
      existing = [@cwd, @checkout].compact.uniq.map { |d| File.join(d, DOT_WF) }.find { |d| Dir.exist?(d) }
      if existing
        @state_root = existing
        @state_source = "the repository's existing .wf/"
      elsif !git?
        @state_root = File.join(@cwd, DOT_WF)
        @state_source = "not a git repository: .wf/ in the directory"
      else
        *owner, last = @name.split("/")
        @state_root = File.join(Project.state_home(@env), *owner, "#{last}-#{checkout_tag}")
        @state_source = "per project"
      end
    end

    # Eight hex of the sha256 of the main checkout's real path.
    def checkout_tag = Digest::SHA256.hexdigest(File.realpath(@checkout))[0, 8]

    def git(*args)
      out, _err, st = Subprocess.capture3("git", "-C", @toplevel, *args)
      st.success? ? out : nil
    end

  end
end
