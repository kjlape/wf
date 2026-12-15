# frozen_string_literal: true

require "fileutils"

module Wf
  # `wf skill`: the skills wf ships for coding agents, from skill/<dir>/SKILL.md
  # with {{version}} filled in. wf-run also lists the current project's
  # workflows where {{workflows}} is; installed, it points at `wf skill run`.
  class Skills
    DIR = File.join(Wf::ROOT, "skill")

    # name: the skill's name (and its directory under skills/).
    Skill = Struct.new(:name, :dir)
    STUB = Skill.new("wf", "wf")
    ONBOARD = Skill.new("wf-onboard", "wf-onboard")
    RUN = Skill.new("wf-run", "wf-run")
    ALL = [STUB, ONBOARD, RUN].freeze

    INSTALLED_WORKFLOWS = <<~TEXT.chomp
      ## This project's workflows

      This file is static. Run `wf skill run` in the project for its workflows, the inputs each needs and the exact command to start each.
    TEXT

    def initialize(env:, project:, trust:)
      @env = env
      @project = project
      @trust = trust
    end

    def text(skill, live: true)
      body = File.read(File.join(DIR, skill.dir, "SKILL.md")).gsub("{{version}}", VERSION)
      body.gsub("{{workflows}}") { skill == RUN && live ? listing : INSTALLED_WORKFLOWS }
    end

    # Writes the skill to <config dir>/skills/<name>; returns the directory.
    def install(skill)
      base = @env["CLAUDE_CONFIG_DIR"].to_s.empty? ? File.join(Config.home(@env), ".claude") : @env["CLAUDE_CONFIG_DIR"]
      dir = File.join(base, "skills", skill.name)
      FileUtils.mkdir_p(dir)
      File.write(File.join(dir, "SKILL.md"), text(skill, live: false))
      dir
    end

    private

    # The cwd's project: each workflow with its inputs and the command that
    # starts it. Never raises: whatever stops the listing is said instead.
    def listing
      path = @project.workflow_path
      return "## This project's workflows\n\nThere is no workflow for #{@project.name} yet. `wf skill onboard` has you write one with the owner." unless path

      "## Workflows in #{@project.display(path)}\n\n#{workflow_lines(path)}"
    rescue Config::Error => e
      "## This project's workflows\n\n#{e.message}"
    end

    def workflow_lines(path)
      definition = Loader.load_file(path, trust: @trust, project: @project.info)
      return "The workflow file declares no workflows." if definition.workflows.empty?

      definition.workflows.values.map { |w| line(w) }.join("\n")
    rescue Loader::Untrusted => e
      "Not listed: the workflow is not trusted yet (sha256 #{e.bundle&.digest}). " \
        "If you were asked to run one, run it anyway; see Start a run."
    rescue StandardError, ScriptError => e
      "Not listed: the workflow did not load (#{e.message.lines.first.to_s.strip})"
    end

    def line(workflow)
      inputs = workflow.inputs.map { |i| "#{RunInputs::FLAG} #{i}=<value>" }
      names = " (inputs: #{workflow.inputs.join(", ")})" unless workflow.inputs.empty?
      about = "#{workflow.description.sub(/[.!?]\z/, "")}. " if workflow.description
      "- `#{workflow.name}`#{names}: #{about}wf run #{[workflow.name, *inputs, "[--background]", "<request>"].join(" ")}"
    end
  end
end
