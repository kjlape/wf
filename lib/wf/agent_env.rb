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
    # Never picked, whatever the whitelist says, though a pattern naming them
    # is valid (owner, 03): which multiplexer and pane a run is in is wf's to
    # set, and a run never picks its mux server from the caller. TMUX and
    # TMUX_PANE name the caller's server and pane; TMUX_TMPDIR moves tmux's
    # default server, and HERDR_* name herdr's pane, tab and workspace and
    # which herdr runs. wf carries TMUX_TMPDIR and HERDR_BIN_PATH itself
    # where it means to (StartRun::ENV_KEYS, Systemd::CARRIED, the handover),
    # by its own rules; the whitelist is no second way in.
    RESERVED = %w[TMUX TMUX_PANE TMUX_TMPDIR].freeze
    RESERVED_PREFIXES = %w[HERDR_].freeze

    # What changed from one pick to the next: names, in order.
    Diff = Data.define(:changed, :unset, :added) do
      def empty? = changed.empty? && unset.empty? && added.empty?
    end

    def self.pattern?(text) = text.match?(PATTERN) && text.match?(/[^*]/)

    def self.reserved?(name) = RESERVED.include?(name) || name.start_with?(*RESERVED_PREFIXES)

    # env less the RESERVED variables.
    def self.unreserved(env) = env.reject { |name, _| reserved?(name) }

    # The variables in env whose names match any pattern, in name order,
    # never a RESERVED one: every use of the whitelist (launches, the TUI's
    # tab, the daemon's record, the unit, status) picks through here. A
    # value set empty is kept: set empty is not unset.
    def self.select(env, patterns)
      return {} if patterns.empty?

      re = Regexp.union(patterns.map { |p| /\A#{p.split("*", -1).map { |s| Regexp.escape(s) }.join(".*")}\z/ })
      unreserved(env).select { |name, value| !value.nil? && name.match?(re) }.sort.to_h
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
