# frozen_string_literal: true

require "json"

module Wf
  # The owner's user-level config, $XDG_CONFIG_HOME/wf/config.toml. Only the
  # TOML wf needs is read: `[section]` headers, `key = "string"` and
  # `key = ["string", ...]`, with comments. Anything else is refused by line,
  # so nothing is half-read.
  #
  #   workflow_repos = ["~/src/workflows"]
  #
  #   [daemon]
  #   stop_timeout = "15m"
  class Config
    class Error < StandardError; end

    # Known keys per section; nil is the top level, before any [section].
    KEYS = { nil => %w[workflow_repos], "daemon" => %w[stop_timeout] }.freeze
    STRING = /"(?:[^"\\]|\\.)*"/
    LINE = /\A([A-Za-z_][A-Za-z0-9_-]*)\s*=\s*(.+?)\s*\z/
    SECTION = /\A\[\s*([A-Za-z_][A-Za-z0-9_-]*)\s*\]\z/
    DURATION = /\A([1-9][0-9]*)([smh])\z/
    UNITS = { "s" => 1, "m" => 60, "h" => 3600 }.freeze
    BAD_DURATION = %(must be "none" or a duration like "15m")

    attr_reader :path, :workflow_repos, :daemon_stop_timeout

    # Seconds for "<n>s", "<n>m" or "<n>h" (n >= 1); nil for "none", which
    # means no limit. The one duration parser: the config's stop_timeout and
    # wf daemon stop --timeout. The error's message is the rule alone, for the
    # caller to prefix with where the text came from.
    def self.duration(text)
      return nil if text == "none"

      m = text.to_s.match(DURATION) or raise Error, BAD_DURATION
      Integer(m[1]) * UNITS.fetch(m[2])
    end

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

    # { "key" => value, "section" => { "key" => value } }; validated values
    # (stop_timeout in seconds or nil), so errors still name their line.
    def self.parse(text, path)
      section = nil
      text.each_line.with_index(1).each_with_object({}) do |(raw, n), out|
        line = strip_comment(raw).strip
        next if line.empty?

        if (h = line.match(SECTION))
          section = h[1]
          raise Error, "wf: #{path}:#{n}: unknown section [#{section}] (known: #{KEYS.keys.compact.join(", ")})" unless KEYS.key?(section)
          raise Error, "wf: #{path}:#{n}: [#{section}] appears twice" if out.key?(section)

          out[section] = {}
          next
        end

        m = line.match(LINE) or raise Error, "wf: #{path}:#{n}: not read (wf reads only key = \"string\" and key = [\"string\", ...])"
        unless KEYS[section].include?(m[1])
          where = section ? " in [#{section}]" : ""
          raise Error, "wf: #{path}:#{n}: unknown key #{m[1]}#{where} (known: #{KEYS[section].join(", ")})"
        end

        v = value(m[2], path, n)
        if section
          out[section][m[1]] = section_value(section, m[1], v, path, n)
        else
          out[m[1]] = v
        end
      end
    end

    def self.section_value(section, key, value, path, n)
      case [section, key]
      when %w[daemon stop_timeout]
        begin
          duration(value.is_a?(String) ? value : nil)
        rescue Error
          raise Error, "wf: #{path}:#{n}: #{key} #{BAD_DURATION}"
        end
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
      @daemon_stop_timeout = values.fetch("daemon", {})["stop_timeout"]
    end
  end
end
