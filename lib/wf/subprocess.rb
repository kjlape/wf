# frozen_string_literal: true

require "open3"

module Wf
  # The commands wf runs for itself: herdr's, tmux's and git's. They stay in wf's own
  # process group, so that Ctrl-C ends them with the run and git's hooks,
  # filters and transports can ask at the terminal. The terminal sends Ctrl-\
  # to that whole group too, so while a runner traps it (DetachSignal) they
  # start with SIGQUIT ignored, which exec keeps.
  module Subprocess
    IGNORING_QUIT = ["/bin/sh", "-c", 'trap "" QUIT; exec "$@"', "sh"].freeze
    QUIT = Signal.list.fetch("QUIT")

    class << self
      # Set while this process's Ctrl-\ is a request to detach.
      attr_writer :quit_trapped

      # Open3.capture3 of argv, which may start with an env and take
      # stdin_data:.
      def capture3(*argv, **opts)
        return Open3.capture3(*argv, **opts) unless @quit_trapped

        env = argv.first.is_a?(Hash) ? argv.shift : {}
        out, err, st = Open3.capture3(env, *IGNORING_QUIT, *argv, **opts)
        # Killed before the shell's trap, so argv had not started.
        out, err, st = Open3.capture3(env, *IGNORING_QUIT, *argv, **opts) while st.termsig == QUIT
        # What the shell exits with where spawning argv itself raises; a
        # command that ran may exit so too (git, when a hook's command is
        # not there).
        check_executable!(argv.first, env) if [126, 127].include?(st.exitstatus)

        [out, err, st]
      end

      private

      # Raises as spawning command does when it can't be found or executed,
      # on the PATH it was given.
      def check_executable!(command, env)
        path = env.fetch("PATH") { ENV["PATH"] } or return
        dirs = command.include?("/") ? ["."] : path.split(File::PATH_SEPARATOR)
        files = dirs.map { |d| File.expand_path(command, d.empty? ? "." : d) }
        return if files.any? { |f| File.file?(f) && File.executable?(f) }

        raise files.any? { |f| File.exist?(f) } ? Errno::EACCES : Errno::ENOENT, command
      end
    end
  end
end
