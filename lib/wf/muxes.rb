# frozen_string_literal: true

require_relative "adapter"
require_relative "adapters/herdr"
require_relative "adapters/tmux"
require_relative "bundle"

module Wf
  # The one registry of terminal multiplexers (cycle multiplexers, D9): a
  # kind the DSL accepts maps to its adapter class, or to nil while no
  # adapter is built for it. Every adapter wf runs a workflow's agents in is
  # built here.
  module Muxes
    KINDS = { herdr: Adapters::Herdr, tmux: Adapters::Tmux }

    # An adapter for kind. options: the workflow's `mux` options; socket: is
    # passed on (herdr ignores it).
    def self.build(kind, env:, invocation_dir:, options: {})
      adapter = KINDS[kind] or
        raise Adapter::Error, "wf: mux #{kind.inspect} is not built yet " \
                              "(known: #{KINDS.select { |_, c| c }.keys.map(&:inspect).join(", ")})"
      adapter.new(env: env, invocation_dir: invocation_dir, socket: options[:socket])
    end

    # The TUI's own multiplexer, for its notifications (D23): inside tmux
    # ($TMUX set), tmux in host mode, on $TMUX's server; otherwise herdr.
    def self.host(env, invocation_dir:)
      return Adapters::Herdr.new(env: env, invocation_dir: invocation_dir) if env["TMUX"].to_s.empty?

      Adapters::Tmux.new(env: env, invocation_dir: invocation_dir, host: true)
    end

    HERDR = { kind: :herdr, socket: nil }.freeze

    # The multiplexer a run used, {kind:, socket:}: what its workflow.bound
    # recorded (cycle multiplexers 02); in a log from before that, its bound
    # source's `mux` call, never evaluated. Without one, or when the log or
    # source can't be read, herdr.
    def self.of_run(store, run)
      bound = store.events(run).find { |e| e["type"] == "workflow.bound" } or return HERDR
      if (mux = bound.dig("payload", "mux"))
        return { kind: mux.fetch("kind").to_sym, socket: mux["socket"] }
      end

      Bundle.parse(store.blob(bound.dig("payload", "digest"))).mux_call || HERDR
    rescue StandardError
      HERDR
    end
  end
end
