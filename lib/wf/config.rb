# frozen_string_literal: true

require "json"

module Wf
  # The owner's user-level config, $XDG_CONFIG_HOME/wf/config.toml. Only the
  # TOML wf needs is read: `key = "string"` and `key = ["string", ...]`, with
  # comments. Anything else is refused by line, so nothing is half-read.
  #
  #   workflow_repos = ["~/dev/kjlape/client-workflows"]
  class Config
    class Error < StandardError; end

    KEYS = %w[workflow_repos].freeze
    STRING = /"(?:[^"\\]|\\.)*"/
    LINE = /\A([A-Za-z_][A-Za-z0-9_-]*)\s*=\s*(.+?)\s*\z/

    attr_reader :path, :workflow_repos

    def self.path(env)
      base = env["XDG_CONFIG_HOME"]
      base = File.join(home(env), ".config") if base.nil? || base.empty?
      File.join(base, "wf", "config.toml")
    end

    def self.home(env) = env["HOME"].to_s.empty? ? Dir.home : env["HOME"]

    # path for people to read, with ~ for the home directory.
    def self.tilde(path, env)
      home = home(env)
      path.start_with?("#{home}/") ? "~/#{path.delete_prefix("#{home}/")}" : path
    end

    def self.load(env)
      path = path(env)
      values = File.exist?(path) ? parse(File.read(path), path) : {}
      new(path, values, home(env))
    end

    def self.parse(text, path)
      text.each_line.with_index(1).each_with_object({}) do |(raw, n), out|
        line = strip_comment(raw).strip
        next if line.empty?

        m = line.match(LINE) or raise Error, "wf: #{path}:#{n}: not read (wf reads only key = \"string\" and key = [\"string\", ...])"
        raise Error, "wf: #{path}:#{n}: unknown key #{m[1]} (known: #{KEYS.join(", ")})" unless KEYS.include?(m[1])

        out[m[1]] = value(m[2], path, n)
      end
    end

    def self.value(text, path, n)
      return JSON.parse(text) if text.match?(/\A#{STRING}\z/o)

      if (m = text.match(/\A\[\s*((?:#{STRING}\s*,\s*)*(?:#{STRING})?)\s*,?\s*\]\z/o))
        return m[1].scan(STRING).map { |s| JSON.parse(s) }
      end

      raise Error, "wf: #{path}:#{n}: not read (wf reads only key = \"string\" and key = [\"string\", ...])"
    end

    # Drops a # comment that is not inside a string.
    def self.strip_comment(line)
      out = +""
      in_string = false
      escaped = false
      line.each_char do |c|
        if in_string
          if escaped then escaped = false
          elsif c == "\\" then escaped = true
          elsif c == '"' then in_string = false
          end
        elsif c == "#"
          break
        elsif c == '"'
          in_string = true
        end
        out << c
      end
      out
    end

    def initialize(path, values, home)
      @path = path
      repos = values.fetch("workflow_repos", [])
      raise Error, "wf: #{path}: workflow_repos must be a list of strings" unless repos.is_a?(Array)

      @workflow_repos = repos.map { |r| File.expand_path(r.sub(/\A~(?=\/|\z)/, home)) }.freeze
    end
  end
end
