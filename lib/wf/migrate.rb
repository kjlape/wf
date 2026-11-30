# frozen_string_literal: true

require "rubygems"

module Wf
  # `wf migrate <from> <to>`: what a project's workflow must change to move
  # from one wf version to a later one, as one skill any agent can follow.
  # Each step is DIR/<version>.md: what changed for workflows in that version.
  # The skill is DIR/SKILL.md with the steps after from, up to and including
  # to, in version order.
  module Migrate
    class Error < StandardError; end

    DIR = File.join(Wf::ROOT, "skill", "wf-migrate")
    NOTHING = "Nothing to change: no wf version in this range changed what a workflow must say or do.\n"

    module_function

    def skill(from, to, dir: DIR, current: VERSION)
      from, to = [from, to].map { |v| version!(v) }
      raise Error, "wf: migrate goes forward only (from #{from} to #{to})" if from > to
      if to > Gem::Version.new(current)
        raise Error, "wf: wf #{current} knows migrations up to #{current}, not #{to}; run a newer wf's migrate"
      end

      body = steps(dir).select { |v, _| v > from && v <= to }
                       .map { |v, path| "## wf #{v}\n\n#{File.read(path).strip}\n" }
      File.read(File.join(dir, "SKILL.md"))
          .gsub("{{from}}", from.to_s).gsub("{{to}}", to.to_s)
          .gsub("{{steps}}", body.empty? ? NOTHING : body.join("\n"))
    end

    # [[version, path]] for every <version>.md in dir, oldest first.
    def steps(dir)
      Dir[File.join(dir, "*.md")].filter_map do |path|
        name = File.basename(path, ".md")
        [Gem::Version.new(name), path] if Gem::Version.correct?(name) && name.match?(/\A\d/)
      end.sort_by(&:first)
    end

    def version!(v)
      raise Error, "wf: #{v.inspect} is not a version (like #{VERSION})" unless v.to_s.match?(/\A\d+(\.\d+)*\z/)

      Gem::Version.new(v)
    end
  end
end
