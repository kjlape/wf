# frozen_string_literal: true

require "json"
require "digest"
require "fileutils"
require_relative "project"

module Wf
  # The state roots wf has run in on this machine, one file each under
  # $XDG_STATE_HOME/wf/projects/, so the inbox can list every project's runs
  # (cycle decoupling-core 02, 06). A note says only where a root is; each
  # project's runs stay in its own root.
  class Projects
    Noted = Struct.new(:name, :root, :checkout, keyword_init: true)

    def initialize(env)
      @env = env
      @dir = File.join(Project.state_home(env), "projects")
    end

    def note(project)
      FileUtils.mkdir_p(@dir)
      path = File.join(@dir, "#{Digest::SHA256.hexdigest(project.state_root)[0, 16]}.json")
      body = JSON.generate("name" => project.name, "root" => project.state_root, "checkout" => project.checkout)
      File.write(path, "#{body}\n") unless File.exist?(path) && read(path) == "#{body}\n"
    rescue SystemCallError
      nil # the inbox misses this project until the next note; the run goes on
    end

    # True when two paths are one directory: equal, or the same device and
    # inode, as when a container mounts a state directory at two paths (which
    # realpath would not see).
    def self.same_root?(a, b) = File.expand_path(a) == File.expand_path(b) || File.identical?(a, b)

    # Every noted root that still has runs, sorted by name. A root noted under
    # two paths is listed once, by its path under this environment's state
    # home if it has one: that is the path a run started here carries.
    def all
      home = "#{Project.state_home(@env)}/"
      noted.sort_by { |p| [p.root.start_with?(home) ? 0 : 1, p.root] }
           .each_with_object([]) { |p, kept| kept << p if kept.none? { |k| Projects.same_root?(k.root, p.root) } }
           .sort_by { |p| [p.name, p.root] }
    end

    private

    # UTF-8, whatever the locale: a project's name or path may not be ASCII.
    def read(path) = File.read(path, encoding: "UTF-8")

    def noted
      return [] unless Dir.exist?(@dir)

      Dir.glob(File.join(@dir, "*.json")).filter_map do |f|
        h = JSON.parse(read(f))
        Noted.new(name: h["name"], root: h["root"], checkout: h["checkout"]) if Dir.exist?(File.join(h["root"], "runs"))
      rescue JSON::ParserError, SystemCallError
        nil
      end
    end
  end
end
