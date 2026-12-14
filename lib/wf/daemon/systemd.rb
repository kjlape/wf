# frozen_string_literal: true

require "etc"
require "fileutils"
require "open3"
require "securerandom"
require_relative "../config"

module Wf
  class Daemon
    # The systemd user unit (D9). Every systemctl call goes through run:
    # ->(*argv) { [out, err, status] }, so tests pass a recorder and never
    # touch systemd. A command that fails raises Failed, one line naming the
    # command and its stderr.
    class Systemd
      UNIT = "wf-daemon.service"
      RUN = ->(*argv) { Open3.capture3(*argv) }
      # The installer's variables that move where the daemon reads and writes
      # (its state dir, the project list, config), which herdr it calls or
      # where tmux's default server is (TMUX_TMPDIR), so the service and the
      # CLI agree. WF_STATE_DIR is one project's root, not the daemon's: the
      # daemon sets it per child.
      CARRIED = %w[XDG_STATE_HOME XDG_CONFIG_HOME HERDR_BIN_PATH TMUX_TMPDIR].freeze

      # How word escapes a character in quotes; another control character is
      # \xNN.
      ESCAPES = { "\n" => "\\n", "\t" => "\\t", '"' => '\\"', "\\" => "\\\\" }.freeze

      class Failed < StandardError; end

      # The user loginctl's linger is for: $USER, else the process's.
      def self.user(env) = env["USER"].to_s.empty? ? Etc.getpwuid(Process.uid).name : env["USER"]

      def initialize(env:, run: RUN)
        @env = env
        @run = run
      end

      # Where the user manager reads units: its own XDG_CONFIG_HOME, else its
      # HOME's .config (the installer's XDG_CONFIG_HOME does not move it). When
      # its environment can't be read, $HOME/.config, systemd's default.
      def unit_path
        @unit_path ||= begin
          manager = manager_env
          base = manager["XDG_CONFIG_HOME"].to_s
          home = manager["HOME"].to_s.empty? ? Config.home(@env) : manager["HOME"]
          base = File.join(home, ".config") if base.empty?
          File.join(base, "systemd", "user", UNIT)
        end
      end

      def installed? = File.file?(unit_path)

      # [out, err, status] of `systemctl --user start wf-daemon.service`.
      def start = systemctl("start", UNIT)

      # Whether the unit is inactive: it was never started, or its process
      # exited cleanly. Not one that failed, nor one systemd is restarting.
      # False when systemctl can't say.
      def inactive?
        out, _, status = systemctl("show", "--property=ActiveState", "--value", UNIT)
        status&.success? == true && out.strip == "inactive"
      rescue SystemCallError
        false
      end

      # D9's unit, with PATH and each CARRIED variable set (not empty) in env,
      # then agents (the whitelisted agent variables, AgentEnv.select's) not
      # named already. Each is a word as systemd reads it (see word).
      def unit_text(bin_dir:, path:, agents: {})
        carried = [["PATH", path], *CARRIED.map { [_1, @env[_1]] }.reject { _2.to_s.empty? }]
        environment = (carried + agents.reject { |name, _| name == "PATH" || CARRIED.include?(name) }.to_a)
                      .map { |name, value| "Environment=#{word("#{name}=#{value}")}" }.join("\n")
        <<~INI
          [Unit]
          Description=wf daemon: holds wf runs
          After=herdr.service

          [Service]
          Type=simple
          ExecStart=#{word(File.join(bin_dir, "wf"))} daemon run
          Restart=on-failure
          RestartSec=2
          KillMode=control-group
          #{environment}

          [Install]
          WantedBy=default.target
        INI
      end

      # Writes the unit, reloads systemd, enables the service (and starts it
      # when start), and turns on linger for user unless it is on. A running
      # service is not restarted. Whether the unit file changed (false when it
      # is new). The file is the owner's alone (0600): agents' values may be
      # secrets, so they go into a private file renamed over the unit, never
      # into an older unit that may be wider.
      def install!(bin_dir:, path:, user:, start: true, agents: {})
        text = unit_text(bin_dir: bin_dir, path: path, agents: agents)
        before = File.file?(unit_path) ? File.read(unit_path) : nil
        FileUtils.mkdir_p(File.dirname(unit_path))
        write_private(text)
        check!("systemctl", "--user", "daemon-reload")
        check!("systemctl", "--user", "enable", *("--now" if start), UNIT)
        check!("loginctl", "enable-linger", user) unless linger?(user)
        !before.nil? && before != text
      end

      # Disables and stops the service, removes the unit, reloads systemd.
      # Linger is left as it is: other user services may need it.
      def uninstall!
        check!("systemctl", "--user", "disable", "--now", UNIT)
        FileUtils.rm_f(unit_path)
        check!("systemctl", "--user", "daemon-reload")
      end

      # Off too when loginctl can't say: a user with no session and no linger
      # is not known to logind.
      def linger?(user)
        check!("loginctl", "show-user", user, "--property=Linger").strip == "Linger=yes"
      rescue Failed
        false
      end

      private

      # text into a new 0600 file beside the unit, renamed over it; the
      # file is removed when that fails. A unit that is a symlink stays one
      # (05): the file goes beside, and over, what the link names.
      def write_private(text)
        target = resolve(unit_path)
        tmp = "#{target}.tmp-#{SecureRandom.hex(4)}"
        File.open(tmp, File::WRONLY | File::CREAT | File::EXCL, 0o600) { |f| f.write(text) }
        File.rename(tmp, target)
      rescue StandardError
        FileUtils.rm_f(tmp) if tmp
        raise
      end

      # path with each symlink followed, a dangling one's target included;
      # Errno::ELOOP past 40 links, as the kernel's open would say.
      def resolve(path)
        40.times do
          return path unless File.symlink?(path)

          path = File.expand_path(File.readlink(path), File.dirname(path))
        end
        raise Errno::ELOOP, unit_path
      end

      def systemctl(*args) = @run.call("systemctl", "--user", *args)

      # The user manager's environment (`systemctl --user show-environment`),
      # {} when it can't be read.
      def manager_env
        out, _, status = systemctl("show-environment")
        return {} unless status&.success?

        out.each_line.filter_map do |line|
          name, value = line.chomp.split("=", 2)
          [name, unquote(value)] if value && name.match?(/\A[A-Za-z_][A-Za-z0-9_]*\z/)
        end.to_h
      rescue StandardError
        {}
      end

      # A value as show-environment prints it: bare, or $'...' / "..." with
      # backslash escapes when it holds a space or other special character.
      def unquote(value)
        body = value[/\A\$'(.*)'\z/m, 1] || value[/\A"(.*)"\z/m, 1] or return value
        body.gsub(/\\(.)/m) { { "n" => "\n", "t" => "\t" }.fetch(_1, _1) }
      end

      # The command's stdout, or Failed.
      def check!(*argv)
        out, err, status = begin
          @run.call(*argv)
        rescue SystemCallError => e
          ["", e.message, nil]
        end
        raise Failed, "#{argv.join(" ")} failed: #{err.strip}" unless status&.success?

        out
      end

      # A word as systemd reads it (systemd.syntax(7) "Quoting"): it expands %
      # specifiers, so % is doubled, and unquotes with C escapes, inside quotes
      # or out, so a word with whitespace, a quote, a backslash or a control
      # character is double-quoted with \\, \" and \n, \t or \xNN. $ means
      # nothing in Environment=.
      def word(text)
        text = text.gsub("%", "%%")
        return text unless text.match?(/[\s"'\\[:cntrl:]]/)

        "\"#{text.gsub(/["\\[:cntrl:]]/) { ESCAPES.fetch(_1) { |c| format("\\x%02x", c.ord) } }}\""
      end
    end
  end
end
