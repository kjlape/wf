# frozen_string_literal: true

require "test_helper"

# `wf daemon start` and `restart` through the user unit, when the unit's old
# process is still on its way out: the daemon frees its lock a moment before
# its process exits, so `systemctl start` finds the unit active, succeeds and
# does nothing, and the clean exit that follows is not one systemd restarts.
# systemd is a stand-in (Unit): nothing here touches the real one.
class DaemonUnitStartTest < Minitest::Test
  Status = Struct.new(:success?)
  UNIT = "wf-daemon.service"
  START = ["systemctl", "--user", "start", UNIT].freeze
  SHOW = ["systemctl", "--user", "show", "--property=ActiveState", "--value", UNIT].freeze

  # A unit as systemd keeps it. state: its ActiveState now. states: what each
  # question about it finds, in turn (the last one stays). A start of an
  # active unit does nothing; one of any other makes it active and calls
  # on_start, unless the daemon exits at once.
  class Unit
    attr_reader :calls

    def initialize(*states, on_start: -> {}, start: ["", "", Status.new(true)], show: Status.new(true), exits: false)
      @states = states
      @on_start = on_start
      @start = start
      @show = show
      @exits = exits
      @calls = []
    end

    # What the unit does on the nth (from 1) question about it.
    def on_show(&block) = @on_show = block

    def call(*argv)
      @calls << argv
      case argv
      when START then start
      when SHOW
        @on_show&.call(shows)
        @states.shift if @states.size > 1 && shows > 1
        [@show.success? ? "#{@states.first}\n" : "", "", @show]
      else ["", "", Status.new(true)]
      end
    end

    def starts = @calls.count(START)
    def shows = @calls.count(SHOW)
    def to_proc = method(:call).to_proc

    private

    def start
      return ["", "", Status.new(true)] if %w[active activating deactivating].include?(@states.first) && starts == 1
      return @start unless @start.last.success?

      @states = ["active"] unless @exits
      @on_start.call
      @start
    end
  end

  def setup
    # A short prefix: a unix socket path is limited to 107 bytes.
    @tmp = File.realpath(Dir.mktmpdir("wfd"))
    @env = { "XDG_STATE_HOME" => File.join(@tmp, "s"), "XDG_CONFIG_HOME" => File.join(@tmp, "c"), "HOME" => @tmp,
             "PATH" => "/usr/bin", "CLAUDE_CONFIG_DIR" => File.join(@tmp, "claude") }
    unit = File.join(@tmp, ".config", "systemd", "user", UNIT)
    FileUtils.mkdir_p(File.dirname(unit))
    File.write(unit, "[Service]\n")
    @daemons = []
  end

  def teardown
    @daemons.each { |daemon, _| daemon.stop }
    @daemons.each { |_, thread| thread.join(5) }
    FileUtils.rm_rf(@tmp)
  end

  def paths = Wf::Daemon::Paths.new(@env)
  def flag = Wf::Daemon::StopFlag.new(@env)

  def start_daemon
    daemon = Wf::Daemon.new(env: @env, out: StringIO.new, signals: [], mux_health: { herdr: ->(_) { "up" } })
    @daemons << [daemon, Thread.new { daemon.run }]
    deadline = Time.now + 10
    sleep 0.02 until Wf::Daemon::Client.running?(@env) || Time.now > deadline
  end

  def wf(*args, run:, wait: 10)
    out = StringIO.new
    err = StringIO.new
    code = Wf::Daemon::Command.new(env: @env, cwd: @tmp, out: out, err: err, clock: Wf::FakeClock.new,
                                   bin_dir: "/opt/wf/bin", run: run.to_proc, wait: wait).call(args)
    [code, out.string, err.string]
  end

  SILENT = "wf: the daemon did not answer within %s s; see journalctl --user -u wf-daemon.service\n"

  # The no-op start: the unit is still active for the old process, then goes
  # inactive.
  def test_a_start_that_met_the_old_process_on_its_way_out_starts_the_unit_again
    unit = Unit.new("active", "deactivating", "inactive", on_start: -> { start_daemon })
    code, out, err = wf("start", run: unit)
    assert_equal [0, ""], [code, err]
    assert_equal "wf: the daemon is running (wf #{Wf::VERSION}, pid #{Process.pid})\n", out
    assert_equal 2, unit.starts
  end

  def test_a_restart_that_met_the_old_process_on_its_way_out_brings_the_daemon_back
    start_daemon
    unit = Unit.new("active", "inactive", on_start: -> { start_daemon })
    code, out, err = wf("restart", run: unit)
    assert_equal [0, ""], [code, err]
    assert_equal "wf: the daemon is on wf #{Wf::VERSION}; resumed 0 runs\n", out.lines.last
    assert_equal 2, unit.starts
  end

  def test_an_install_that_met_the_old_process_on_its_way_out_starts_the_unit
    FileUtils.mkdir_p(bin = File.join(@tmp, "bin"))
    File.write(File.join(bin, "systemctl"), "#!/bin/sh\nexit 1\n") # on PATH; never run
    File.chmod(0o755, File.join(bin, "systemctl"))
    @env["PATH"] = bin
    flag.write!(why: nil) # the stop's, which an install leaves
    unit = Unit.new("inactive", on_start: -> { start_daemon })
    code, out, err = wf("install", run: unit)
    assert_equal [0, 1], [code, unit.starts], err
    assert_match(/ is running \(wf /, out)
  end

  # Another start's daemon, or a slow one: active all along.
  def test_a_daemon_slow_to_answer_is_not_started_twice
    unit = Unit.new("activating", "active")
    unit.on_show { |n| start_daemon if n == 3 }
    code, _, err = wf("start", run: unit)
    assert_equal [0, 1], [code, unit.starts], err
  end

  # systemd restarts a daemon that fails, and gives up on it: never wf.
  def test_a_unit_that_fails_is_left_to_systemd
    unit = Unit.new("activating", "activating", "failed")
    assert_equal [1, "", format(SILENT, 0.5)], wf("start", run: unit, wait: 0.5)
    assert_equal 1, unit.starts
    assert_operator unit.shows, :>=, 3
  end

  def test_a_unit_that_keeps_exiting_cleanly_is_started_again_only_once
    unit = Unit.new("active", "inactive", exits: true)
    assert_equal [1, "", format(SILENT, 0.8)], wf("start", run: unit, wait: 0.8)
    assert_equal 2, unit.starts
  end

  def test_a_second_start_that_fails_is_said
    unit = Unit.new("active", "inactive", start: ["", "Start request repeated too quickly.\n", Status.new(false)])
    assert_equal [1, "", "wf: systemctl --user start #{UNIT} failed: Start request repeated too quickly.\n"],
                 wf("start", run: unit)
  end

  def test_systemctl_that_cannot_say_the_state_starts_nothing_more
    unit = Unit.new("inactive", show: Status.new(false))
    assert_equal [1, "", format(SILENT, 0.5)], wf("start", run: unit, wait: 0.5)
    gone = ->(*argv) { argv == SHOW ? raise(Errno::ENOENT, "systemctl") : ["", "", Status.new(true)] }
    assert_equal [1, "", format(SILENT, 0.5)], wf("start", run: gone, wait: 0.5)
  end

  # A wf daemon stop given while the start waits: the unit is inactive
  # because it was asked to be.
  def test_a_stop_asked_for_meanwhile_is_not_undone
    unit = Unit.new("active", "inactive")
    unit.on_show { |n| flag.write!(why: "kernel update") if n == 1 }
    assert_equal [1, "", format(SILENT, 0.5)], wf("start", run: unit, wait: 0.5)
    assert_equal 1, unit.starts
    assert flag.request
  end

  # A daemon outside the unit that has the lock but does not answer yet: a
  # second one would only fail on the lock.
  def test_a_daemon_outside_the_unit_is_not_joined_by_a_second
    paths.prepare!
    File.open(paths.lock, File::RDWR | File::CREAT) do |lock|
      lock.flock(File::LOCK_EX)
      unit = Unit.new("active", "inactive")
      assert_equal [1, "", format(SILENT, 0.5)], wf("start", run: unit, wait: 0.5)
      assert_equal 1, unit.starts
    end
  end
end
