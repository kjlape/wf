# frozen_string_literal: true

require "json"
require_relative "hooks"
require_relative "agent_env"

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
  #
  #   [agents]
  #   env = ["EXAMPLE_*"]  # a whitelist added to CLAUDE_CONFIG_DIR; * is any run of characters (AgentEnv)
  #
  #   [hooks.github]          # an inbox hook (Hooks::Hook)
  #   adapter = "wf-hook-github"
  #   whitelist = ["octocat"]
  #   sends = ["questions", "steps", "trust"]  # optional; ["questions"] when left out
  #
  #   [hooks.github.repos]    # one level of sub-table, keys may be quoted
  #   "acme/storefront" = "example/inbox"
  class Config
    class Error < StandardError; end

    # Known keys per section; nil is the top level, before any [section].
    KEYS = { nil => %w[workflow_repos], "daemon" => %w[stop_timeout], "agents" => %w[env] }.freeze
    STRING = /"(?:[^"\\]|\\.)*"/
    BARE = /[A-Za-z_][A-Za-z0-9_-]*/
    LINE = /\A(#{BARE}|#{STRING})\s*=\s*(.+?)\s*\z/o
    # [section], [hooks.<name>] or [hooks.<name>.<sub>]; dots may have spaces.
    HEADER = /\A\[\s*(#{BARE}(?:\s*\.\s*#{BARE})*)\s*\]\z/o
    HOOK_NAME = /\A[a-z][a-z0-9_-]*\z/
    # wf's own keys in a hook's table, both required; sends is wf's too, and optional.
    WF_HOOK_KEYS = %w[adapter whitelist].freeze
    # What a hook's sends may name.
    SENDS = %w[questions steps trust].freeze
    NOT_READ = %(not read (wf reads only key = "string" and key = ["string", ...]))
    DURATION = /\A([1-9][0-9]*)([smh])\z/
    UNITS = { "s" => 1, "m" => 60, "h" => 3600 }.freeze
    BAD_DURATION = %(must be "none" or a duration like "15m")
    BAD_AGENT_ENV = "must be a list of variable names, each may have * (any run of characters)"

    # agent_env: the whole whitelist, AgentEnv::ALWAYS then [agents] env.
    attr_reader :path, :workflow_repos, :daemon_stop_timeout, :agent_env, :hooks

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
      values = File.exist?(path) ? parse(File.read(path, encoding: "UTF-8"), path) : {}
      new(path, values, home(env))
    rescue SystemCallError => e
      raise Error, "wf: #{path}: #{e.message}"
    end

    # { "key" => value, "section" => { "key" => value }, "hooks" => { name =>
    # { "key" => value, "sub" => { "key" => "string" } } } }; validated values
    # (stop_timeout in seconds or nil), so errors still name their line.
    def self.parse(text, path)
      out = {}
      table = [:top, out]
      headers = {}
      raise Error, "wf: #{path}: not UTF-8" unless text.valid_encoding?

      text.each_line.with_index(1) do |raw, n|
        line = strip_comment(raw).strip
        next if line.empty?

        if (h = line.match(HEADER))
          table = header(h[1].split(".").map(&:strip), out, headers, "wf: #{path}:#{n}:", n)
          next
        end

        m = line.match(LINE) or raise Error, "wf: #{path}:#{n}: #{NOT_READ}"
        key(table, m[1], value(m[2], path, n), path, n)
      rescue JSON::ParserError # an escape that isn't one
        raise Error, "wf: #{path}:#{n}: #{NOT_READ}"
      end
      check_hooks(out.fetch("hooks", {}), headers, path)
      out
    end

    # The table a [header] opens: [kind, hash, section name].
    def self.header(parts, out, headers, at, n)
      return section_table(parts, out, at) unless parts.first == "hooks"

      name, sub, *deeper = parts.drop(1)
      raise Error, "#{at} [hooks] needs a name: [hooks.<name>]" unless name
      raise Error, "#{at} [#{parts.join(".")}] nests too deep (one level under a hook)" unless deeper.empty?

      hooks = out["hooks"] ||= {}
      if sub.nil?
        raise Error, "#{at} hook name #{name} must match [a-z][a-z0-9_-]*" unless name.match?(HOOK_NAME)
        raise Error, "#{at} [hooks.#{name}] appears twice" if hooks.key?(name)

        headers[name] = n
        [:hook, hooks[name] = {}]
      else
        hook = hooks[name] or raise Error, "#{at} [hooks.#{name}.#{sub}] is under no [hooks.#{name}] above it"
        raise Error, "#{at} [hooks.#{name}.#{sub}]: adapter and whitelist are wf's keys, not tables" if WF_HOOK_KEYS.include?(sub)
        raise Error, "#{at} [hooks.#{name}.#{sub}]: sends is wf's key, not a table" if sub == "sends"
        raise Error, "#{at} [hooks.#{name}.#{sub}] appears twice" if hook.key?(sub)

        [:sub, hook[sub] = {}]
      end
    end

    def self.section_table(parts, out, at)
      section = parts.join(".")
      unless parts.size == 1 && KEYS.key?(section)
        raise Error, "#{at} unknown section [#{section}] (known: #{[*KEYS.keys.compact, "hooks.<name>"].join(", ")})"
      end
      raise Error, "#{at} [#{section}] appears twice" if out.key?(section)

      [:section, out[section] = {}, section]
    end

    # Puts key = value in the table the last header opened, or refuses it.
    def self.key(table, raw, value, path, n)
      kind, hash, section = table
      quoted = raw.start_with?('"')
      key = quoted ? JSON.parse(raw) : raw
      raise Error, "wf: #{path}:#{n}: a quoted key is read only in a hook's sub-table, such as [hooks.<name>.repos]" if quoted && kind != :sub

      case kind
      when :hook then hash[key] = hook_value(key, value, "wf: #{path}:#{n}:")
      when :sub
        raise Error, "wf: #{path}:#{n}: a hook's sub-table holds only strings" unless value.is_a?(String)

        hash[key] = value
      else
        unless KEYS[section].include?(key)
          where = section ? " in [#{section}]" : ""
          raise Error, "wf: #{path}:#{n}: unknown key #{key}#{where} (known: #{KEYS[section].join(", ")})"
        end
        hash[key] = section ? section_value(section, key, value, path, n) : value
      end
    end

    def self.hook_value(key, value, at)
      case key
      when "adapter"
        raise Error, "#{at} adapter must be a string" unless value.is_a?(String) && !value.empty?
      when "whitelist"
        raise Error, "#{at} whitelist must be a non-empty list of strings" unless value.is_a?(Array) && !value.empty?
      when "sends" then check_sends(value, at)
      end
      value
    end

    def self.check_sends(value, at)
      raise Error, "#{at} sends must be a non-empty list of strings" unless value.is_a?(Array) && !value.empty?

      unknown = value.find { |word| !SENDS.include?(word) }
      raise Error, "#{at} sends: unknown #{JSON.generate(unknown)} (known: #{SENDS.join(", ")})" if unknown

      twice = value.find { |word| value.count(word) > 1 }
      raise Error, "#{at} sends: #{JSON.generate(twice)} appears twice" if twice
    end

    # A hook table without adapter or whitelist, named by its header's line.
    def self.check_hooks(hooks, headers, path)
      hooks.each do |name, table|
        WF_HOOK_KEYS.each do |k|
          raise Error, "wf: #{path}:#{headers[name]}: [hooks.#{name}] has no #{k}" unless table.key?(k)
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
      when %w[agents env]
        raise Error, "wf: #{path}:#{n}: env #{BAD_AGENT_ENV}" unless value.is_a?(Array)

        bad = value.find { |p| !AgentEnv.pattern?(p) }
        raise Error, "wf: #{path}:#{n}: env: #{JSON.generate(bad)} #{BAD_AGENT_ENV}" if bad

        value
      end
    end

    def self.value(text, path, n)
      return JSON.parse(text) if text.match?(/\A#{STRING}\z/o)

      if (m = text.match(/\A\[\s*((?:#{STRING}\s*,\s*)*(?:#{STRING})?)\s*,?\s*\]\z/o))
        return m[1].scan(STRING).map { |s| JSON.parse(s) }
      end

      raise Error, "wf: #{path}:#{n}: #{NOT_READ}"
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
      @agent_env = (AgentEnv::ALWAYS | values.fetch("agents", {}).fetch("env", [])).freeze
      @hooks = values.fetch("hooks", {}).map do |name, table|
        Hooks::Hook.new(name: name, adapter: table["adapter"], whitelist: table["whitelist"],
                        sends: table["sends"], settings: table.except(*WF_HOOK_KEYS, "sends")).freeze
      end.freeze
    end
  end
end
