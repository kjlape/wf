# frozen_string_literal: true

require "fileutils"
require "json"
require "securerandom"
require_relative "../agent_env"

module Wf
  class Daemon
    # The agent variables (AgentEnv) a daemon was started with, values and
    # all (Agent env 02b): written by the daemon at boot, kept after it
    # exits, so a restart can start the next one with them and start and
    # restart can say what changed. Mode 0600, as values may be secrets;
    # what is said about them names variables, never values.
    # {"pid", "patterns", "env"}.
    class EnvRecord
      CLAUDE = "CLAUDE_CONFIG_DIR"

      # The whitelist in env's config. When the config can't be read the
      # daemon still starts, with the last daemon's recorded whitelist
      # (05), else AgentEnv::ALWAYS: so a restore gives back all it
      # recorded and the new record keeps it, rather than only ALWAYS's.
      def self.patterns(env)
        Config.load(env).agent_env
      rescue Config::Error
        AgentEnv::ALWAYS | (new(Paths.new(env)).read&.fetch("patterns") || [])
      end

      # What a detached daemon starts with when it restores (04b, owner):
      # env with the record's values over it, those the whitelist
      # (patterns, the config's now) still matches; and a line for each it
      # keeps over another value of env's, by name. A name env lacks is
      # what restoring is for, so is not said.
      def self.restore(env, record, patterns)
        kept = AgentEnv.select(record["env"], patterns)
        over = kept.select { |name, value| env.key?(name) && env[name] != value }.keys
        [env.merge(kept), over.map { |n| "wf: kept the last daemon's #{n} (this shell's differs; --fresh-env takes it)" }]
      end

      # One line per variable that differs between two records' env, in
      # name order.
      def self.changes(before, now)
        d = AgentEnv.diff(before, now)
        lines = d.changed.map { |n| [n, "differs from the last daemon's"] } +
                d.unset.map { |n| [n, "is unset (was set)#{"; agents will use ~/.claude" if n == CLAUDE}"] } +
                d.added.map { |n| [n, "is set (was unset)"] }
        lines.sort.map { |n, said| "wf: the new daemon's #{n} #{said}" }
      end

      # What is said of a new daemon's env with no record to compare it
      # with: only a missing CLAUDE_CONFIG_DIR, worded as changes words it.
      def self.unrecorded(env)
        env.key?(CLAUDE) ? [] : ["wf: the new daemon's #{CLAUDE} is unset; agents will use ~/.claude"]
      end

      # wf daemon status's line: each pattern in order, a name as set or
      # unset, a glob as the names it matched or none, and one that can
      # only name reserved variables as reserved (05). Only
      # CLAUDE_CONFIG_DIR's value is shown; others may be tokens.
      def self.summary(record)
        env = record["env"]
        seen = []
        record["patterns"].flat_map do |pattern|
          next ["#{pattern} reserved"] if AgentEnv.reserved_pattern?(pattern)

          matched = AgentEnv.select(env, [pattern]).keys
          next ["#{pattern} #{pattern.include?("*") ? "none" : "unset"}"] if matched.empty?

          names = matched - seen
          seen.concat(names)
          names.map { |n| n == CLAUDE ? "#{n}=#{env[n]}" : "#{n} set" }
        end.join(", ")
      end

      def initialize(paths)
        @paths = paths
      end

      # The record, or nil when there is none or it can't be read: its env
      # must be names to strings and its patterns strings, as a restart
      # spawns with them once the old daemon is stopped. Its env never has a
      # RESERVED variable, which one written before 03 or 04b might.
      def read
        h = JSON.parse(File.read(@paths.agent_env))
        return unless h.is_a?(Hash) && strings?(h["env"]) && h["patterns"].is_a?(Array) &&
                      h["patterns"].all?(String)

        h.merge("env" => AgentEnv.unreserved(h["env"]))
      rescue SystemCallError, JSON::ParserError
        nil
      end

      def write!(pid:, patterns:, env:)
        tmp = "#{@paths.agent_env}.tmp-#{SecureRandom.hex(4)}"
        File.open(tmp, File::WRONLY | File::CREAT | File::EXCL, 0o600) do |f|
          f.write("#{JSON.generate("pid" => pid, "patterns" => patterns, "env" => env)}\n")
        end
        File.rename(tmp, @paths.agent_env)
      ensure
        FileUtils.rm_f(tmp) if tmp
      end

      # What a daemon started with env records.
      def record!(pid:, env:)
        patterns = EnvRecord.patterns(env)
        write!(pid: pid, patterns: patterns, env: AgentEnv.select(env, patterns))
      end

      private

      def strings?(env) = env.is_a?(Hash) && env.all? { |k, v| k.is_a?(String) && v.is_a?(String) }
    end
  end
end
