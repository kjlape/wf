# frozen_string_literal: true

module Wf
  # Inbox hooks: agents' open questions forwarded to services the owner
  # configured as [hooks.<name>] tables, each through an adapter executable
  # that speaks adapters/PROTOCOL.md.
  module Hooks
    # name: the table's name; adapter: the command; whitelist: the remote
    # identities whose answers count; settings: every other key, and each
    # sub-table, for the adapter, as read; sends: the kinds of thing it sends
    # (Config::SENDS), only questions unless its table says.
    Hook = Struct.new(:name, :adapter, :whitelist, :settings, :sends, keyword_init: true) do
      def initialize(sends: nil, **rest) = super(sends: sends || %w[questions], **rest)
    end

    # The adapters shipped with wf (adapters/<dir>/<adapter>).
    BUNDLED = File.join(Wf::ROOT, "adapters")

    # Where an adapter command runs from (P7): itself when it is an absolute
    # path; else the first executable of that name on env's PATH (the owner's
    # own copy wins); else wf's bundled adapters/*/<adapter>; else nil.
    def self.resolve(adapter, env, bundled: BUNDLED)
      return (adapter if runnable?(adapter)) if adapter.start_with?("/")
      return nil if adapter.include?("/")

      dirs = env["PATH"].to_s.split(File::PATH_SEPARATOR).reject(&:empty?)
      dirs += Dir.children(bundled).sort.map { |d| File.join(bundled, d) } if File.directory?(bundled)
      dirs.map { |d| File.join(d, adapter) }.find { |path| runnable?(path) }
    end

    # An error as a hook's reason for failing: its message's first line, in
    # UTF-8 as the state file takes it.
    def self.reason(error) = error.message.dup.force_encoding("UTF-8").scrub.lines.first.to_s.strip

    # <run>@<project>, as `wf reply --run` takes it, from an item's key.
    def self.run_of(key) = key.to_s.sub(/:\d+(?:\.\d+)?@/, "@")

    # A remote identity, for comparing: ignoring the case of ASCII letters alone.
    # Other foldings make two people's names one (U+212A, the Kelvin sign, a k).
    def self.fold(name) = name.downcase(:ascii)
    def self.same_name?(one, other) = fold(one) == fold(other)

    def self.runnable?(path) = File.file?(path) && File.executable?(path)
  end
end

require_relative "hooks/answers"
require_relative "hooks/reactions"
require_relative "hooks/state"
require_relative "hooks/health"
require_relative "hooks/call"
require_relative "hooks/poll"
require_relative "hooks/outcome"
require_relative "hooks/kinds"
require_relative "hooks/close"
require_relative "hooks/pass"
require_relative "hooks/command"
