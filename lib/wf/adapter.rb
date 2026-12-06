# frozen_string_literal: true

module Wf
  # The only interface between the runner and a terminal multiplexer.
  class Adapter
    class Error < StandardError; end
    # The mux's command is not installed (not on PATH).
    class Missing < Error; end
    # The mux went away under a run: its server is shutting down (a clean
    # reboot stops it first) or nothing answers where it should be. Not the
    # run's fault: the runner leaves the run for recovery instead of ending it.
    class Unavailable < Error; end

    Handle = Struct.new(:tab_id, :pane_id)

    # Seconds a resume waits for an adopted tab's agent to come back (after a
    # reboot herdr restores it a few seconds after its server is up).
    RESTORE_GRACE = 15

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

    # A resume asks, after #adopt, whether the tab's agent is (or comes) back
    # within grace seconds: :back or :lost. command is the recorded launch
    # command. Adapters that cannot see an agent restoring answer at once.
    def await_agent(handle, command:, grace:) # rubocop:disable Lint/UnusedMethodArgument
      alive?(handle) ? :back : :lost
    end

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
