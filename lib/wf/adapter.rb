# frozen_string_literal: true

require "shellwords"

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

    # run: the run the window belongs to, for an adapter that tags its
    # windows with it; nil when unknown.
    Handle = Struct.new(:window_id, :pane_id, :run)

    # Names a pane's foreground may have while it shows only its shell.
    SHELLS = %w[sh bash dash zsh fish ksh mksh tcsh csh nu login].freeze

    # The program a recorded launch command starts: the basename of its first
    # word that is not env, exec or NAME=value. nil when there is none, the
    # command is more than one shell command, or that word is a shell (the
    # pane's own login shell would match it) or a wrapper's flag
    # (`env -i ...`): the agent is then found as a launcher's.
    def self.agent_name(command)
      unquoted = command.to_s.gsub(/'[^']*'|"(?:\\.|[^"\\])*"/, "")
      return if unquoted.match?(/[;|]|&&/)

      words = Shellwords.split(command.to_s)
      word = words.find { |w| !%w[env exec].include?(w) && !w.match?(/\A[A-Za-z_][A-Za-z0-9_]*=/) }
      name = word && File.basename(word)
      name unless name.nil? || name.start_with?("-") || SHELLS.include?(name)
    rescue ArgumentError
      nil
    end

    # Seconds a resume waits for an adopted window's agent to come back (after a
    # reboot herdr restores it a few seconds after its server is up).
    RESTORE_GRACE = 15

    # Any of :status, :group, :notify, :read, :restore. All are optional.
    # :restore: after a reboot the multiplexer brings its agents back by
    # itself, so recovery waits for it before resuming runs.
    def capabilities = []

    # The multiplexer's name in messages ("herdr", "tmux"): the class's.
    def name = self.class.name.split("::").last.downcase

    # What the TUI's notices call the place a launch opened: herdr's tabs,
    # tmux's windows (cycle multiplexers 09).
    def window_word = "tab"

    # The agent_unseen message's advice on why the mux never saw the agent,
    # or nil when it has none to give.
    def unseen_hint = nil

    # => Handle. env values are non-secret. group is an id from #group, when
    # the adapter has the :group capability and the run has one.
    def launch(command:, env:, cwd:, label:, group: nil) = raise(NotImplementedError)

    # Optional (:group): open a container for a run's windows around its worktree.
    # Returns an opaque group id.
    def group(path:, repo:, label:) = raise(NotImplementedError)

    # With :group, true when every run gets a group, worktree or not; false
    # when only a run's worktree does.
    def group_each_run? = false

    # Paste-aware; the agent receives text as one prompt.
    def send_text(handle, text) = raise(NotImplementedError)

    # True while the launched command's process runs, not merely while the pane exists.
    def alive?(handle) = raise(NotImplementedError)

    # A resumed runner takes over a window an earlier runner launched. Adapters
    # that guess liveness for a new window must not guess for this one.
    def adopt(_handle) = nil

    # A resume asks, after #adopt, whether the window's agent is (or comes) back
    # within grace seconds: :back or :lost. command is the recorded launch
    # command. Adapters that cannot see an agent restoring answer at once.
    def await_agent(handle, command:, grace:) # rubocop:disable Lint/UnusedMethodArgument
      alive?(handle) ? :back : :lost
    end

    # Closes the handle's window; one that is already gone is not an error.
    def close(handle) = raise(NotImplementedError)

    # True while the handle's window exists (wf clean asks before closing).
    def window_exists?(_handle) = raise(NotImplementedError)

    # Optional (:notify): a desktop notification the owner sees from any window.
    def notify(title:, body:) = raise(NotImplementedError)

    # Brings the handle's window to the front (the TUI's g): nil, or a
    # notice when it can't, such as the command that would.
    def focus(_handle) = raise(NotImplementedError)

    # :busy | :idle | :unknown. Only meaningful with the :status capability.
    def status(_handle) = :unknown

    # The multiplexer's line in the daemon's status: "up" unless the adapter
    # can tell more.
    def health = "up"

    # Called once at bind; returns warnings to print.
    def bind! = []
  end
end
