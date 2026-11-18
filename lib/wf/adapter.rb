# frozen_string_literal: true

module Wf
  # The only interface between the runner and a terminal multiplexer.
  class Adapter
    class Error < StandardError; end

    Handle = Struct.new(:tab_id, :pane_id)

    # Any of :status, :group, :notify, :read. All are optional.
    def capabilities = []

    # => Handle. env values are non-secret. group is an id from #group, when
    # the adapter has the :group capability and the run has one.
    def launch(command:, env:, cwd:, label:, group: nil) = raise(NotImplementedError)

    # Optional (:group): open a container for a run's tabs around its worktree.
    # Returns an opaque group id.
    def group(path:, repo:, label:) = raise(NotImplementedError)

    # Paste-aware; the agent receives text as one prompt.
    def send_text(handle, text) = raise(NotImplementedError)

    # True while the launched command's process runs, not merely while the pane exists.
    def alive?(handle) = raise(NotImplementedError)

    # A resumed runner takes over a tab an earlier runner launched. Adapters
    # that guess liveness for a new tab must not guess for this one.
    def adopt(_handle) = nil

    # Closes the handle's tab; a tab that is already gone is not an error.
    def close(handle) = raise(NotImplementedError)

    # True while a tab with this id exists (wf clean asks before closing).
    def tab_exists?(_tab_id) = raise(NotImplementedError)

    # Optional (:notify): a desktop notification the owner sees from any tab.
    def notify(title:, body:) = raise(NotImplementedError)

    # Brings a tab to the front (the TUI's g).
    def focus(_tab_id) = raise(NotImplementedError)

    # :busy | :idle | :unknown. Only meaningful with the :status capability.
    def status(_handle) = :unknown

    # Called once at bind; returns warnings to print.
    def bind! = []
  end
end
