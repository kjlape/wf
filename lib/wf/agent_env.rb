# frozen_string_literal: true

module Wf
  # The environment variables agents need, named by the config's whitelist
  # ([agents] env): a name, or a name with `*`s, each matching any run of
  # characters, none included (`EXAMPLE_*`, `*_TOKEN`). Names match case and
  # all. A pattern of stars alone would pass every variable, so is no pattern.
  # Pure: what is picked, and what changed between two picks, by name only,
  # since some values are secrets.
  module AgentEnv
    PATTERN = /\A[A-Za-z_*][A-Za-z0-9_*]*\z/
    # Carried to every agent whatever the config says (owner): without it an
    # agent is logged out. [agents] env adds to these.
    ALWAYS = %w[CLAUDE_CONFIG_DIR].freeze

    # What changed from one pick to the next: names, in order.
    Diff = Data.define(:changed, :unset, :added) do
      def empty? = changed.empty? && unset.empty? && added.empty?
    end

    def self.pattern?(text) = text.match?(PATTERN) && text.match?(/[^*]/)

    # The variables in env whose names match any pattern, in name order. A
    # value set empty is kept: set empty is not unset.
    def self.select(env, patterns)
      return {} if patterns.empty?

      re = Regexp.union(patterns.map { |p| /\A#{p.split("*", -1).map { |s| Regexp.escape(s) }.join(".*")}\z/ })
      env.select { |name, value| !value.nil? && name.match?(re) }.sort.to_h
    end

    # What a launch passes explicitly: select, less wf's own WF_* variables,
    # which wf sets (or leaves unset) itself, whatever the whitelist says.
    def self.launch(env, patterns) = select(env, patterns).reject { |name, _| name.start_with?("WF_") }

    def self.diff(before, now)
      Diff.new(changed: (before.keys & now.keys).reject { |k| before[k] == now[k] }.sort,
               unset: (before.keys - now.keys).sort, added: (now.keys - before.keys).sort)
    end
  end
end
