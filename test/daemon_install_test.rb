# frozen_string_literal: true

require "test_helper"

# Cycle daemon 07: `wf daemon install` and `uninstall` (D9). systemctl and
# loginctl are a recorder: nothing here touches systemd or the real
# ~/.config/systemd. PATH names a directory holding a stand-in `systemctl`
# that is never run, so the "on PATH" check passes on any machine.
class DaemonInstallTest < Minitest::Test
  Status = Struct.new(:success?)
  OK = Status.new(true)

  def with_env
    Dir.mktmpdir("wfd") do |dir|
      dir = File.realpath(dir)
      bin = File.join(dir, "bin")
      FileUtils.mkdir_p(bin)
      File.write(File.join(bin, "systemctl"), "#!/bin/sh\nexit 1\n")
      File.chmod(0o755, File.join(bin, "systemctl"))
      env = { "XDG_STATE_HOME" => File.join(dir, "s"), "XDG_CONFIG_HOME" => File.join(dir, "c"), "HOME" => dir,
              "PATH" => "#{bin}:/usr/bin", "USER" => "owner", "WF_BIN_DIR" => "/opt/wf/bin" }
      yield env, dir
    end
  end

  SHOW_ENV = %w[systemctl --user show-environment].freeze
  # with_env's shell has no CLAUDE_CONFIG_DIR and no daemon has recorded one.
  NO_CLAUDE = "wf: the unit leaves CLAUDE_CONFIG_DIR unset; agents will use ~/.claude\n"

  # Where the user manager reads units when its environment names no
  # XDG_CONFIG_HOME (the recorder answers show-environment with nothing): its
  # HOME's .config, never the installer's XDG_CONFIG_HOME.
  def unit_path(env) = File.join(env["HOME"], ".config", "systemd", "user", "wf-daemon.service")

  def wf(env, *args, run:, wait: 10)
    out = StringIO.new
    err = StringIO.new
    bin_dir = env["WF_BIN_DIR"].to_s.empty? ? Wf::CLI::BIN_DIR : env["WF_BIN_DIR"]
    code = Wf::Daemon::Command.new(env: env, cwd: Dir.tmpdir, out: out, err: err, clock: Wf::Clock.new,
                                   bin_dir: bin_dir, run: run, wait: wait).call(args)
    [code, out.string, err.string]
  end

  def start_daemon(env)
    daemon = Wf::Daemon.new(env: env, out: StringIO.new, signals: [])
    thread = Thread.new { daemon.run }
    deadline = Time.now + 10
    sleep 0.05 until Wf::Daemon::Client.running?(env) || Time.now > deadline
    [daemon, thread]
  end

  # A recording runner: `enable --now` starts a daemon in a thread, as
  # systemd would; `answers` maps an argv to [out, err, status].
  class Recorder
    attr_reader :calls, :started

    def initialize(env, test, answers = {})
      @env = env
      @test = test
      @answers = answers
      @calls = []
    end

    def call(*argv)
      @calls << argv
      return @answers[argv] if @answers.key?(argv)

      @started ||= @test.start_daemon(@env) if argv.include?("enable") && argv.include?("--now")
      ["", "", OK]
    end

    def to_proc = method(:call).to_proc

    def stop
      @started&.first&.stop
      @started&.last&.join(5)
    end
  end

  def recorder(env, answers = {})
    rec = Recorder.new(env, self, answers)
    yield rec
  ensure
    rec.stop
  end

  UNIT = <<~INI
    [Unit]
    Description=wf daemon: holds wf runs
    After=herdr.service

    [Service]
    Type=simple
    ExecStart=/opt/wf/bin/wf daemon run
    Restart=on-failure
    RestartSec=2
    KillMode=control-group
    Environment=PATH=%<path>s
    Environment=XDG_STATE_HOME=%<state>s
    Environment=XDG_CONFIG_HOME=%<config>s

    [Install]
    WantedBy=default.target
  INI

  def test_install_writes_the_unit_enables_it_turns_on_linger_and_waits_for_the_daemon
    with_env do |env|
      recorder(env) do |rec|
        code, out, err = wf(env, "install", run: rec.to_proc)
        assert_equal 0, code, err
        assert_equal format(UNIT, path: env["PATH"], state: env["XDG_STATE_HOME"], config: env["XDG_CONFIG_HOME"]), File.read(unit_path(env))
        assert_equal [SHOW_ENV,
                      %w[systemctl --user daemon-reload],
                      %w[systemctl --user enable --now wf-daemon.service],
                      %w[loginctl show-user owner --property=Linger],
                      %w[loginctl enable-linger owner]], rec.calls
        assert_equal "wf: the daemon starts at boot and is running (wf #{Wf::VERSION}, pid #{Process.pid})\n", out
        assert_equal NO_CLAUDE, err
      end
    end
  end

  def test_install_leaves_linger_alone_when_it_is_already_on
    with_env do |env|
      recorder(env, { %w[loginctl show-user owner --property=Linger] => ["Linger=yes\n", "", OK] }) do |rec|
        code, _, err = wf(env, "install", run: rec.to_proc)
        assert_equal 0, code, err
        refute_includes rec.calls, %w[loginctl enable-linger owner]
      end
    end
  end

  def test_install_turns_on_linger_when_loginctl_does_not_know_the_user
    with_env do |env|
      unknown = ["", "Failed to get user: User owner is not logged in or lingering\n", Status.new(false)]
      recorder(env, { %w[loginctl show-user owner --property=Linger] => unknown }) do |rec|
        code, _, err = wf(env, "install", run: rec.to_proc)
        assert_equal 0, code, err
        assert_equal %w[loginctl enable-linger owner], rec.calls.last
      end
    end
  end

  def test_install_without_systemctl_on_path_is_refused_and_writes_nothing
    with_env do |env, dir|
      env["PATH"] = File.join(dir, "empty")
      recorder(env) do |rec|
        code, out, err = wf(env, "install", run: rec.to_proc)
        assert_equal 1, code
        assert_equal "", out
        assert_equal "wf daemon install needs systemd's user manager (systemctl --user); " \
                     "wf works without the daemon\n", err
        assert_empty rec.calls
        refute File.exist?(unit_path(env))
      end
    end
  end

  def test_a_failing_enable_is_one_line_naming_the_command_and_its_stderr
    with_env do |env|
      failed = ["", "Failed to connect to bus: No medium found\n", Status.new(false)]
      recorder(env, { %w[systemctl --user enable --now wf-daemon.service] => failed }) do |rec|
        code, out, err = wf(env, "install", run: rec.to_proc)
        assert_equal 1, code
        assert_equal "", out
        assert_equal "wf: systemctl --user enable --now wf-daemon.service failed: " \
                     "Failed to connect to bus: No medium found\n", err
        refute_includes rec.calls.map(&:first), "loginctl"
      end
    end
  end

  def test_install_from_a_checkout_says_so_and_goes_on
    with_env do |env|
      env.delete("WF_BIN_DIR")
      recorder(env) do |rec|
        code, _, err = wf(env, "install", run: rec.to_proc)
        assert_equal 0, code, err
        assert_equal "wf: installed from a checkout (#{Wf::CLI::BIN_DIR}); bin/install puts wf on PATH first\n#{NO_CLAUDE}", err
        assert_includes File.read(unit_path(env)), "ExecStart=#{Wf::CLI::BIN_DIR}/wf daemon run\n"
      end
    end
  end

  def test_install_again_with_a_changed_path_rewrites_the_unit_and_restarts_nothing
    with_env do |env|
      recorder(env) do |rec|
        assert_equal 0, wf(env, "install", run: rec.to_proc).first
        pid = rec.started.first.pid

        env["PATH"] = "#{env["PATH"]}:/opt/agents/bin"
        code, out, err = wf(env, "install", run: rec.to_proc)
        assert_equal 0, code, err
        assert_includes File.read(unit_path(env)), "Environment=PATH=#{env["PATH"]}\n"
        assert_equal "wf: the unit changed; wf daemon restart picks it up\n" \
                     "wf: the daemon starts at boot and is running (wf #{Wf::VERSION}, pid #{pid})\n", out
        refute(rec.calls.any? { |argv| argv.include?("restart") })
      end
    end
  end

  def test_install_again_unchanged_says_nothing_about_the_unit
    with_env do |env|
      recorder(env) do |rec|
        assert_equal 0, wf(env, "install", run: rec.to_proc).first
        code, out, = wf(env, "install", run: rec.to_proc)
        assert_equal 0, code
        refute_includes out, "unit changed"
      end
    end
  end

  def test_install_beside_a_daemon_started_without_systemd_enables_without_starting
    with_env do |env|
      daemon, thread = start_daemon(env)
      calls = []
      code, out, err = wf(env, "install", run: ->(*argv) { calls << argv && ["", "", OK] })
      assert_equal 0, code, err
      assert_includes calls, %w[systemctl --user enable wf-daemon.service]
      refute(calls.any? { |argv| argv.include?("--now") })
      assert_equal "wf: the daemon was started without systemd; wf daemon restart moves it under systemd\n" \
                   "wf: the daemon starts at boot and is running (wf #{Wf::VERSION}, pid #{Process.pid})\n", out
    ensure
      daemon&.stop
      thread&.join(5)
    end
  end

  def test_install_reports_a_daemon_that_does_not_answer
    with_env do |env|
      run = ->(*_argv) { ["", "", OK] }
      code, out, err = wf(env, "install", run: run, wait: 0.2)
      assert_equal 1, code
      assert_equal "", out
      assert_equal "#{NO_CLAUDE}wf: the daemon did not answer within 0.2 s; see journalctl --user -u wf-daemon.service\n", err
    end
  end

  def test_the_unit_quotes_paths_with_spaces_and_escapes_percent
    systemd = Wf::Daemon::Systemd.new(env: {})
    text = systemd.unit_text(bin_dir: "/opt/my wf/bin", path: "/a b:/c%d")
    assert_includes text, "ExecStart=\"/opt/my wf/bin/wf\" daemon run\n"
    assert_includes text, "Environment=\"PATH=/a b:/c%%d\"\n"
    assert_equal ["Environment=\"PATH=/a b:/c%%d\""], text.lines(chomp: true).grep(/\AEnvironment=/)
  end

  # The daemon must read and write where the CLI does: the installer's state
  # and config homes, and its herdr, go into the unit (quoted as PATH is). An
  # empty one is left out, as wf reads it as unset.
  def test_the_unit_carries_the_installers_state_and_config_homes_and_herdr
    env = { "XDG_STATE_HOME" => "/srv/my state", "XDG_CONFIG_HOME" => "/srv/c%fg", "HERDR_BIN_PATH" => "/opt/herdr/bin/herdr",
            "WF_STATE_DIR" => "/srv/p/.wf" }
    text = Wf::Daemon::Systemd.new(env: env).unit_text(bin_dir: "/opt/wf/bin", path: "/usr/bin")
    assert_equal ["Environment=PATH=/usr/bin", "Environment=\"XDG_STATE_HOME=/srv/my state\"",
                  "Environment=XDG_CONFIG_HOME=/srv/c%%fg", "Environment=HERDR_BIN_PATH=/opt/herdr/bin/herdr"],
                 text.lines(chomp: true).grep(/\AEnvironment=/)

    text = Wf::Daemon::Systemd.new(env: env.merge("XDG_STATE_HOME" => "")).unit_text(bin_dir: "/b", path: "/usr/bin")
    refute_includes text, "XDG_STATE_HOME"
  end

  # Multiplexers 05 (D12): TMUX_TMPDIR moves tmux's default socket, so the
  # daemon's runs must reach the server the installer's shell does.
  def test_the_unit_carries_tmux_tmpdir_when_it_is_set
    text = Wf::Daemon::Systemd.new(env: { "TMUX_TMPDIR" => "/srv/tmux" }).unit_text(bin_dir: "/b", path: "/usr/bin")
    assert_includes text.lines(chomp: true), "Environment=TMUX_TMPDIR=/srv/tmux"
    text = Wf::Daemon::Systemd.new(env: { "TMUX" => "/tmp/x,1,0" }).unit_text(bin_dir: "/b", path: "/usr/bin")
    refute_includes text, "TMUX"
  end

  # Agent env 02c: the whitelisted agent variables go into the unit too,
  # after PATH and CARRIED, and a name already there is not written twice.
  def test_the_unit_carries_the_agent_variables_once
    env = { "XDG_STATE_HOME" => "/srv/s" }
    agents = { "CLAUDE_CONFIG_DIR" => "/srv/claude", "PATH" => "/elsewhere", "XDG_STATE_HOME" => "/srv/s" }
    text = Wf::Daemon::Systemd.new(env: env).unit_text(bin_dir: "/b", path: "/usr/bin", agents: agents)
    assert_equal ["Environment=PATH=/usr/bin", "Environment=XDG_STATE_HOME=/srv/s",
                  "Environment=CLAUDE_CONFIG_DIR=/srv/claude"],
                 text.lines(chomp: true).grep(/\AEnvironment=/)
  end

  # systemd unquotes an Environment= word, C escapes and all, outside quotes
  # too, and expands % specifiers; $ means nothing there. So a word with a
  # space, quote, backslash or control character is double-quoted with \\,
  # \" and \n-style escapes, and % is doubled.
  def test_agent_values_are_quoted_as_systemd_reads_them
    agents = { "A" => "a b", "B" => "c\\d", "D" => "$HOME", "E" => "", "N" => "line\nbreak", "P" => "50%",
               "Q" => "say \"hi\"", "S" => "it's", "T" => "tab\there", "X" => "bell\a" }
    text = Wf::Daemon::Systemd.new(env: {}).unit_text(bin_dir: "/b", path: "/usr/bin", agents: agents)
    assert_equal ["Environment=PATH=/usr/bin", 'Environment="A=a b"', 'Environment="B=c\\\\d"', "Environment=D=$HOME",
                  "Environment=E=", 'Environment="N=line\\nbreak"', "Environment=P=50%%",
                  'Environment="Q=say \\"hi\\""', %(Environment="S=it's"), 'Environment="T=tab\\there"',
                  'Environment="X=bell\\x07"'],
                 text.lines(chomp: true).grep(/\AEnvironment=/)
  end

  # Values may be secrets: the unit is the owner's alone, also one written
  # before with a wider mode.
  def test_the_unit_file_is_readable_by_its_owner_only
    with_env do |env|
      systemd = Wf::Daemon::Systemd.new(env: env, run: ->(*_argv) { ["", "", OK] })
      FileUtils.mkdir_p(File.dirname(unit_path(env)))
      File.write(unit_path(env), "old")
      File.chmod(0o644, unit_path(env))
      assert systemd.install!(bin_dir: "/b", path: "/usr/bin", user: "owner", agents: { "EXAMPLE_TOKEN" => "s3cret" })
      assert_equal 0o600, File.stat(unit_path(env)).mode & 0o777
      assert_includes File.read(unit_path(env)), "Environment=EXAMPLE_TOKEN=s3cret\n"
    end
  end

  # 04c: a reinstall over a unit wider than 0600 never puts the values in
  # it, not even for a moment: the new unit is a private file renamed over
  # the old, whose inode (seen through a hard link) keeps what it had.
  def test_a_reinstall_never_writes_the_values_into_the_old_wider_unit
    with_env do |env, dir|
      systemd = Wf::Daemon::Systemd.new(env: env, run: ->(*_argv) { ["", "", OK] })
      FileUtils.mkdir_p(File.dirname(unit_path(env)))
      File.write(unit_path(env), "old")
      File.chmod(0o644, unit_path(env))
      File.link(unit_path(env), File.join(dir, "old-inode"))
      systemd.install!(bin_dir: "/b", path: "/usr/bin", user: "owner", agents: { "EXAMPLE_TOKEN" => "s3cret" })
      assert_equal "old", File.read(File.join(dir, "old-inode"))
      assert_equal 0o600, File.stat(unit_path(env)).mode & 0o777
      assert_includes File.read(unit_path(env)), "Environment=EXAMPLE_TOKEN=s3cret\n"
      assert_equal ["wf-daemon.service"], Dir.children(File.dirname(unit_path(env)))
    end
  end

  # 05: a unit that is a symlink (a dotfiles checkout, say) stays one: the
  # private file is renamed over the link's target, which ends 0600.
  def test_a_symlinked_unit_is_written_through_to_its_target
    with_env do |env, dir|
      systemd = Wf::Daemon::Systemd.new(env: env, run: ->(*_argv) { ["", "", OK] })
      target = File.join(dir, "dotfiles", "wf-daemon.service")
      FileUtils.mkdir_p(File.dirname(target))
      File.write(target, "old")
      File.chmod(0o644, target)
      FileUtils.mkdir_p(File.dirname(unit_path(env)))
      File.symlink("../../../dotfiles/wf-daemon.service", unit_path(env))
      systemd.install!(bin_dir: "/b", path: "/usr/bin", user: "owner", agents: { "EXAMPLE_TOKEN" => "s3cret" })
      assert File.symlink?(unit_path(env)), "the link stays"
      assert_includes File.read(target), "Environment=EXAMPLE_TOKEN=s3cret\n"
      assert_equal 0o600, File.stat(target).mode & 0o777
      assert_equal ["wf-daemon.service"], Dir.children(File.dirname(target))
    end
  end

  def test_a_unit_that_cannot_be_written_leaves_no_temporary_file
    with_env do |env|
      systemd = Wf::Daemon::Systemd.new(env: env, run: ->(*argv) { flunk "ran #{argv}" unless argv.include?("show-environment") })
      FileUtils.mkdir_p(File.join(unit_path(env), "in-the-way"))
      assert_raises(SystemCallError) do
        systemd.install!(bin_dir: "/b", path: "/usr/bin", user: "owner", agents: { "EXAMPLE_TOKEN" => "s3cret" })
      end
      assert_equal ["wf-daemon.service"], Dir.children(File.dirname(unit_path(env)))
    end
  end

  # install picks the agent variables from its own environment by the
  # config's whitelist and names them, never their values.
  def test_install_writes_the_whitelisted_agent_variables_and_names_them
    with_env do |env, dir|
      FileUtils.mkdir_p(File.join(env["XDG_CONFIG_HOME"], "wf"))
      File.write(File.join(env["XDG_CONFIG_HOME"], "wf", "config.toml"), "[agents]\nenv = [\"EXAMPLE_*\"]\n")
      env.merge!("CLAUDE_CONFIG_DIR" => File.join(dir, "claude"), "EXAMPLE_TOKEN" => "s3cret", "OTHER_TOKEN" => "no")
      recorder(env) do |rec|
        code, out, err = wf(env, "install", run: rec.to_proc)
        assert_equal 0, code, err
        unit = File.read(unit_path(env))
        assert_includes unit, "Environment=CLAUDE_CONFIG_DIR=#{dir}/claude\n"
        assert_includes unit, "Environment=EXAMPLE_TOKEN=s3cret\n"
        refute_includes unit, "OTHER_TOKEN"
        assert_equal "wf: the unit gives agents CLAUDE_CONFIG_DIR, EXAMPLE_TOKEN from this shell; " \
                     "wf daemon install again updates them\n" \
                     "wf: the daemon starts at boot and is running (wf #{Wf::VERSION}, pid #{Process.pid})\n", out
      end
    end
  end

  def write_record(env, vars)
    Wf::Daemon::Paths.new(env).prepare!
    Wf::Daemon::EnvRecord.new(Wf::Daemon::Paths.new(env)).write!(pid: 1, patterns: vars.keys, env: vars)
  end

  def agents_config(env, text)
    FileUtils.mkdir_p(File.join(env["XDG_CONFIG_HOME"], "wf"))
    File.write(File.join(env["XDG_CONFIG_HOME"], "wf", "config.toml"), text)
  end

  # 04c: a name this shell lacks comes from the last daemon's record, as a
  # restart restores it, and install says which came from where. The
  # record's names the whitelist no longer matches are left out. 05 (owner):
  # the record wins over a different value in the shell, as start and
  # restart restore, and each kept is named on err as they name it.
  def test_install_takes_the_last_daemons_record_over_this_shell_and_says_so
    with_env do |env, dir|
      agents_config(env, "[agents]\nenv = [\"EXAMPLE_*\"]\n")
      write_record(env, { "CLAUDE_CONFIG_DIR" => "#{dir}/claude", "EXAMPLE_KEY" => "old", "EXAMPLE_TOKEN" => "t0k",
                          "DROPPED_TOKEN" => "gone" })
      env.merge!("EXAMPLE_KEY" => "new", "EXAMPLE_USER" => "u")
      recorder(env) do |rec|
        code, out, err = wf(env, "install", run: rec.to_proc)
        assert_equal 0, code, err
        assert_equal "wf: kept the last daemon's EXAMPLE_KEY (this shell's differs; --fresh-env takes it)\n", err
        unit = File.read(unit_path(env))
        assert_includes unit, "Environment=CLAUDE_CONFIG_DIR=#{dir}/claude\n"
        assert_includes unit, "Environment=EXAMPLE_KEY=old\n"
        assert_includes unit, "Environment=EXAMPLE_TOKEN=t0k\n"
        assert_includes unit, "Environment=EXAMPLE_USER=u\n"
        refute_includes unit, "DROPPED_TOKEN"
        assert_equal "wf: the unit gives agents EXAMPLE_USER from this shell; wf daemon install again updates them\n" \
                     "wf: the unit gives agents CLAUDE_CONFIG_DIR, EXAMPLE_TOKEN from the last daemon's record, " \
                     "as this shell has none; wf daemon install --fresh-env leaves them out\n" \
                     "wf: the daemon starts at boot and is running (wf #{Wf::VERSION}, pid #{Process.pid})\n", out
        refute_includes out + err, "t0k"
      end
    end
  end

  def test_install_with_fresh_env_takes_this_shells_over_the_record
    with_env do |env, dir|
      write_record(env, { "CLAUDE_CONFIG_DIR" => "#{dir}/claude" })
      env["CLAUDE_CONFIG_DIR"] = "#{dir}/mine"
      recorder(env) do |rec|
        code, _, err = wf(env, "install", "--fresh-env", run: rec.to_proc)
        assert_equal 0, code, err
        assert_equal "", err
        assert_includes File.read(unit_path(env)), "Environment=CLAUDE_CONFIG_DIR=#{dir}/mine\n"
      end
    end
  end

  def test_install_with_fresh_env_takes_only_this_shells_values
    with_env do |env, dir|
      write_record(env, { "CLAUDE_CONFIG_DIR" => "#{dir}/claude" })
      recorder(env) do |rec|
        code, out, err = wf(env, "install", "--fresh-env", run: rec.to_proc)
        assert_equal 0, code, err
        refute_includes File.read(unit_path(env)), "CLAUDE_CONFIG_DIR"
        refute_includes out, "record"
        assert_equal "wf: the unit leaves CLAUDE_CONFIG_DIR unset; agents will use ~/.claude\n", err
      end
    end
  end

  # No record and no variable: the unit leaves it unset, which is said on
  # err, CLAUDE_CONFIG_DIR loudest. A glob that matched nothing is not.
  def test_install_says_which_whitelisted_names_the_unit_leaves_unset
    with_env do |env|
      agents_config(env, "[agents]\nenv = [\"EXAMPLE_KEY\", \"TMUX\", \"EXAMPLE_*\"]\n")
      recorder(env) do |rec|
        code, out, err = wf(env, "install", run: rec.to_proc)
        assert_equal 0, code, err
        assert_equal "wf: the unit leaves CLAUDE_CONFIG_DIR, EXAMPLE_KEY unset; agents will use ~/.claude\n", err
        assert_equal "wf: the daemon starts at boot and is running (wf #{Wf::VERSION}, pid #{Process.pid})\n", out
      end
    end
  end

  def test_install_with_a_config_it_cannot_read_writes_nothing
    with_env do |env|
      FileUtils.mkdir_p(File.join(env["XDG_CONFIG_HOME"], "wf"))
      File.write(File.join(env["XDG_CONFIG_HOME"], "wf", "config.toml"), "[agents]\nenv = [\"*\"]\n")
      calls = []
      code, out, err = wf(env, "install", run: ->(*argv) { calls << argv && ["", "", OK] }, wait: 0.2)
      assert_equal 1, code
      assert_equal "", out
      assert_match %r{\Awf: .*config\.toml:2: }, err
      assert_empty calls
      refute File.exist?(unit_path(env))
    end
  end

  def test_install_again_with_another_state_home_says_the_unit_changed
    with_env do |env, dir|
      recorder(env) do |rec|
        assert_equal 0, wf(env, "install", run: rec.to_proc).first
        first = File.read(unit_path(env))
        env["HERDR_BIN_PATH"] = File.join(dir, "herdr")
        code, out, err = wf(env, "install", run: rec.to_proc)
        assert_equal 0, code, err
        refute_equal first, File.read(unit_path(env))
        assert_includes out, "wf: the unit changed; wf daemon restart picks it up\n"
      end
    end
  end

  # The unit goes where the user manager reads units, which the installer's
  # XDG_CONFIG_HOME does not move: the manager's own XDG_CONFIG_HOME, else
  # its HOME's .config. uninstall removes it from there.
  def test_install_and_uninstall_use_the_user_managers_config_home
    with_env do |env, dir|
      manager = { SHOW_ENV => ["HOME=#{dir}/mhome\nXDG_CONFIG_HOME=#{dir}/mcfg\nLANG=C\n", "", OK] }
      unit = File.join(dir, "mcfg", "systemd", "user", "wf-daemon.service")
      recorder(env, manager) do |rec|
        code, _, err = wf(env, "install", run: rec.to_proc)
        assert_equal 0, code, err
        assert File.file?(unit)
        refute File.exist?(File.join(env["XDG_CONFIG_HOME"], "systemd"))
        refute File.exist?(unit_path(env))
      end
      calls = []
      run = ->(*argv) { calls << argv && (manager[argv] || ["", "", OK]) }
      code, out, err = wf(env, "uninstall", run: run)
      assert_equal 0, code, err
      assert_includes out, "wf: removed;"
      refute File.exist?(unit)
    end
  end

  def test_without_its_own_xdg_config_home_the_unit_goes_under_the_managers_home
    with_env do |env, dir|
      recorder(env, { SHOW_ENV => ["HOME=#{dir}/mhome\n", "", OK] }) do |rec|
        assert_equal 0, wf(env, "install", run: rec.to_proc).first
        assert File.file?(File.join(dir, "mhome", ".config", "systemd", "user", "wf-daemon.service"))
      end
    end
  end

  # show-environment quotes a value with a space as $'...'.
  def test_a_quoted_config_home_from_the_manager_is_unquoted
    with_env do |env, dir|
      recorder(env, { SHOW_ENV => ["XDG_CONFIG_HOME=$'#{dir}/my cfg'\n", "", OK] }) do |rec|
        assert_equal 0, wf(env, "install", run: rec.to_proc).first
        assert File.file?(File.join(dir, "my cfg", "systemd", "user", "wf-daemon.service"))
      end
    end
  end

  # The manager's environment can't be read: $HOME/.config, as systemd's
  # default, not the installer's XDG_CONFIG_HOME.
  def test_when_the_managers_environment_cannot_be_read_the_unit_goes_under_home
    with_env do |env|
      failed = ["", "Failed to connect to bus: No medium found\n", Status.new(false)]
      recorder(env, { SHOW_ENV => failed }) do |rec|
        assert_equal 0, wf(env, "install", run: rec.to_proc).first
        assert File.file?(unit_path(env))
        refute File.exist?(File.join(env["XDG_CONFIG_HOME"], "systemd"))
      end
    end
  end

  # A daemon whose status answers held: the entries given.
  def with_held(env, held)
    status = Wf::Daemon::Server::OPS["status"]
    Wf::Daemon::Server::OPS["status"] = ->(daemon, request) { status.call(daemon, request).merge("held" => held) }
    daemon, thread = start_daemon(env)
    yield
  ensure
    Wf::Daemon::Server::OPS["status"] = status
    daemon&.stop
    thread&.join(5)
  end

  # A run whose log says it is running, in a state root under dir.
  def running_run(dir, run)
    root = File.join(dir, "p", ".wf")
    store = Wf::Store.new(root, clock: Wf::Clock.new)
    store.append(run, type: "run.started", author: "runner", payload: {})
    [store, { "root" => root, "run" => run, "pid" => 1 }]
  end

  def test_uninstall_refuses_while_the_daemon_holds_a_live_run
    with_env do |env, dir|
      FileUtils.mkdir_p(File.dirname(unit_path(env)))
      File.write(unit_path(env), "[Service]\n")
      store, live = running_run(dir, "fix-1")
      _, crashed = running_run(dir, "fix-2")
      reserved = { "root" => live["root"], "run" => "fix-3", "pid" => nil }
      calls = []
      store.hold_run("fix-1") do
        with_held(env, [live, crashed, reserved]) do
          code, out, err = wf(env, "uninstall", run: ->(*argv) { calls << argv && ["", "", OK] })
          assert_equal 1, code
          assert_equal "", out
          assert_equal "wf: the daemon holds 1 live run; wf daemon stop first\n", err
        end
      end
      assert_equal [SHOW_ENV], calls
      assert File.exist?(unit_path(env))
    end
  end

  def test_uninstall_counts_live_runs_in_the_plural
    with_env do |env, dir|
      FileUtils.mkdir_p(File.dirname(unit_path(env)))
      File.write(unit_path(env), "[Service]\n")
      store, one = running_run(dir, "fix-1")
      _, two = running_run(dir, "fix-2")
      store.hold_run("fix-1") do
        store.hold_run("fix-2") do
          with_held(env, [one, two]) do
            code, _, err = wf(env, "uninstall", run: ->(*argv) { argv == SHOW_ENV ? ["", "", OK] : flunk("ran #{argv}") })
            assert_equal [1, "wf: the daemon holds 2 live runs; wf daemon stop first\n"], [code, err]
          end
        end
      end
    end
  end

  # Entries kept for recovery (a crashed run) and reserved ones (pid nil)
  # hold no live run: uninstall goes on, saying the crashed run is now
  # recovered only by a daemon start.
  def test_uninstall_goes_on_past_runs_kept_for_recovery_and_says_so
    with_env do |env, dir|
      FileUtils.mkdir_p(File.dirname(unit_path(env)))
      File.write(unit_path(env), "[Service]\n")
      _, crashed = running_run(dir, "fix-2")
      reserved = { "root" => crashed["root"], "run" => "fix-3", "pid" => nil }
      calls = []
      with_held(env, [crashed, reserved]) do
        code, out, err = wf(env, "uninstall", run: ->(*argv) { calls << argv && ["", "", OK] })
        assert_equal 0, code, err
        assert_equal "wf: 1 crashed run waits for recovery; without the service, only wf daemon start recovers it\n",
                     err
        assert_includes out, "wf: removed;"
      end
      assert_equal [SHOW_ENV, %w[systemctl --user disable --now wf-daemon.service], %w[systemctl --user daemon-reload]],
                   calls
    end
  end

  def test_uninstall_disables_removes_the_unit_and_reloads
    with_env do |env|
      FileUtils.mkdir_p(File.dirname(unit_path(env)))
      File.write(unit_path(env), "[Service]\n")
      calls = []
      code, out, err = wf(env, "uninstall", run: ->(*argv) { calls << argv && ["", "", OK] })
      assert_equal 0, code, err
      assert_equal [SHOW_ENV, %w[systemctl --user disable --now wf-daemon.service], %w[systemctl --user daemon-reload]],
                   calls
      refute File.exist?(unit_path(env))
      assert_equal "wf: removed; linger is left on (loginctl disable-linger owner turns it off)\n", out
    end
  end

  def test_uninstall_when_not_installed_says_so
    with_env do |env|
      calls = []
      code, out, = wf(env, "uninstall", run: ->(*argv) { calls << argv && ["", "", OK] })
      assert_equal 0, code
      assert_equal "wf: wf-daemon.service is not installed; nothing to remove\n", out
      assert_equal [SHOW_ENV], calls
    end
  end

  def test_a_failing_disable_keeps_the_unit
    with_env do |env|
      FileUtils.mkdir_p(File.dirname(unit_path(env)))
      File.write(unit_path(env), "[Service]\n")
      run = ->(*_argv) { ["", "Access denied\n", Status.new(false)] }
      code, _, err = wf(env, "uninstall", run: run)
      assert_equal 1, code
      assert_equal "wf: systemctl --user disable --now wf-daemon.service failed: Access denied\n", err
      assert File.exist?(unit_path(env))
    end
  end

  def test_install_and_uninstall_take_no_arguments
    with_env do |env|
      run = ->(*argv) { flunk "ran #{argv}" }
      assert_equal [64, "", "usage: wf daemon install [--fresh-env]\n"], wf(env, "install", "x", run: run)
      assert_equal [64, "", "usage: wf daemon uninstall\n"], wf(env, "uninstall", "x", run: run)
    end
  end
end
