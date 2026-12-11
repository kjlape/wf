# frozen_string_literal: true

require "json"
require "socket"
require "fileutils"
require "securerandom"
require "time"
require_relative "store"

module Wf
  # The wf daemon (cycle daemon): one per user, found by its lock, answering
  # requests on its socket (D2, D3). It never runs a workflow itself; it holds
  # runs as `wf run` / `wf resume` children (D1, from slice 05).
  class Daemon
    class Error < StandardError; end

    # How the answer to a start or a resume begins while stopping.
    STOPPING = "the daemon is stopping"

    attr_reader :env, :clock, :paths, :pid, :started_at, :wf_argv, :children, :recovery, :hooks, :waiting

    # The wf a child runs (D1): the installed shim's directory, else this
    # checkout's exe/ (as CLI#bin_dir).
    def self.default_wf_argv(env)
      bin = env["WF_BIN_DIR"].to_s.empty? ? File.expand_path("../../exe", __dir__) : env["WF_BIN_DIR"]
      [File.join(bin, "wf")]
    end

    # True while some process holds an exclusive flock on path (as a run's
    # lock: flock locks belong to the open file description, so this works
    # from inside the holder's process too).
    def self.lock_held?(path)
      File.open(path, File::RDONLY) do |f|
        got = f.flock(File::LOCK_SH | File::LOCK_NB)
        f.flock(File::LOCK_UN) if got
        !got
      end
    rescue Errno::ENOENT
      false
    end

    # The health probe of kind when no test injects one: its adapter's
    # health, or "not built" for a kind the registry names without an
    # adapter.
    def self.default_health(kind)
      lambda do |env|
        Muxes::KINDS[kind] ? Muxes.build(kind, env: env, invocation_dir: Dir.pwd).health : "not built"
      end
    end

    # out: where the daemon's own lines go. signals: the ones that stop it
    # (none in tests, which call #stop). mux_health: {kind => ->(env) {
    # String }}, each multiplexer's health (Adapter#health) where the
    # default (Daemon.default_health) is not wanted; herdr_up: ->(env) {
    # bool }, the older form of herdr's: true is "up", false "unreachable".
    # Recovery waits for a multiplexer with :restore, polling each mux_poll
    # seconds, for at most mux_wait; status keeps each answer mux_ttl
    # seconds and waits at most mux_probe_wait seconds for one.
    def initialize(env:, clock: Clock.new, out: $stderr, wf_argv: nil, signals: %w[TERM INT], mux_health: {},
                   herdr_up: nil, mux_poll: 1, mux_wait: nil, mux_ttl: MuxProbe::TTL, mux_probe_wait: MuxProbe::WAIT)
      @env = env
      @clock = clock
      @out = out
      @wf_argv = wf_argv || Daemon.default_wf_argv(env)
      @signals = signals
      @paths = Paths.new(env)
      @children = Children.new(self)
      health = Muxes::KINDS.keys.to_h { |kind| [kind, Daemon.default_health(kind)] }.merge(mux_health)
      health[:herdr] = ->(e) { herdr_up.call(e) ? "up" : "unreachable" } if herdr_up
      @mux_health = health
      @mux_probes = health.to_h { |kind, h| [kind, MuxProbe.new(h, env, ttl: mux_ttl, wait: mux_probe_wait)] }
      @mux_poll = mux_poll
      @mux_wait = mux_wait
      @wake_r, @wake_w = IO.pipe
      @stopping = false
    end

    # The daemon's life: 0 once stopped, 1 when another daemon has the lock
    # or the daemon's directory is unusable.
    def run
      @paths.prepare!
      File.open(@paths.lock, File::RDWR | File::CREAT, 0o600) do |lock|
        unless Store.take_lock(lock)
          @out.puts "wf: the daemon is already running (pid #{File.read(@paths.lock).to_i})"
          return 1
        end
        lock.truncate(0)
        lock.write("#{Process.pid}\n")
        lock.flush
        hold
      end
    rescue Error => e
      @out.puts e.message
      1
    end

    def stop
      @stopping = true
      @wake_w.write_nonblock(".", exception: false)
    end

    def stopping? = @stopping

    # The graceful stop under way ({"id", "why"}, the stop op, D3), or nil.
    # From then on start and resume are refused, and the loop ends once no
    # child is left.
    attr_reader :stop_request

    def request_stop(id:, why:)
      @stop_request = { "id" => id, "why" => why }
      @wake_w.write_nonblock(".", exception: false)
    end

    # A graceful stop was asked for, no child is left (each tick reaps the
    # children that exited; a child's exit wakes the loop, ChildWake) and
    # recovery (08) has settled: it starts no resume once a stop is asked
    # for, but one under way is let finish, so its child is counted.
    # SIGTERM (#stop) does not wait for them (D9).
    def drained? = !@stop_request.nil? && @children.count.zero? && (@recovery.nil? || @recovery.done?)

    # What start and resume answer while stopping.
    def stopping_error
      why = @stop_request && @stop_request["why"]
      why.to_s.empty? ? STOPPING : "#{STOPPING} (#{why})"
    end

    # Each registered multiplexer as status reports it, {"herdr" => "up",
    # "tmux" => "installed (3.7b)"}, in registry order: "waiting" while
    # recovery waits for it; otherwise as it answers now (MuxProbe,
    # recovery's polls among its answers). Recovery's own state, which
    # decides holding runs, is its own.
    def muxes = @mux_probes.keys.to_h { |kind| [kind.to_s, mux(kind)] }

    # herdr's line, kept for clients from before cycle multiplexers.
    def herdr = mux(:herdr)

    def mux(kind)
      @recovery&.state(kind) == "waiting" ? "waiting" : @mux_probes.fetch(kind).state
    end

    private

    # Under the lock: announce, bind, boot, serve; on the way out remove the
    # socket and daemon.json (the lock is released by its caller).
    def hold
      @pid = Process.pid
      @started_at = @clock.now.utc.iso8601
      EnvRecord.new(@paths).record!(pid: @pid, env: @env)
      write_json
      socket = bind
      previous = @signals.to_h { |sig| [sig, Signal.trap(sig) { stop }] }
      ChildWake.add(@wake_w)
      boot
      Server.new(self, socket, @wake_r).serve
      0
    ensure
      @recovery&.stop
      @hooks&.stop
      @waiting&.stop
      ChildWake.remove(@wake_w)
      previous&.each { |sig, handler| Signal.trap(sig, handler || "DEFAULT") }
      socket&.close
      [@paths.socket, @paths.json].each { |f| FileUtils.rm_f(f) }
    end

    # What the daemon does before it serves. Slices add a line each:
    # 08 recovers the runs it held: the registry is swept here, and the wait
    # for each multiplexer with :restore and the resumes run in a thread, so status answers meanwhile.
    # Inbox hooks 10 polls each configured hook, a thread per hook.
    # Trust and step hooks 09 starts the runs whose workflow was trusted.
    def boot
      health = @mux_health.to_h { |kind, h| [kind, @mux_probes.fetch(kind).observing(h)] }
      @recovery = Recovery.new(self, mux_health: health, poll: @mux_poll, wait: @mux_wait || Recovery::MUX_WAIT, out: @out)
      @recovery.start
      @hooks = HooksLoop.new(self, out: @out)
      @hooks.start
      @waiting = WaitingLoop.new(self, out: @out)
      @waiting.start
    end

    def write_json
      body = JSON.generate("pid" => @pid, "version" => VERSION, "version_line" => Wf.version_line,
                           "started_at" => @started_at, "bin" => @wf_argv.first)
      tmp = "#{@paths.json}.tmp-#{SecureRandom.hex(4)}"
      File.write(tmp, "#{body}\n")
      File.rename(tmp, @paths.json)
    end

    # A socket file left by a daemon that died is removed first: the lock
    # says no daemon is using it.
    def bind
      FileUtils.rm_f(@paths.socket)
      socket = UNIXServer.new(@paths.socket)
      File.chmod(0o600, @paths.socket)
      socket
    end
  end
end

require_relative "daemon/paths"
require_relative "daemon/env_record"
require_relative "daemon/server"
require_relative "daemon/child_wake"
require_relative "daemon/client"
require_relative "daemon/systemd"
require_relative "daemon/command"
require_relative "daemon/kill"
require_relative "daemon/stopping"
require_relative "daemon/version"
require_relative "daemon/ops/status"
require_relative "daemon/registry"
require_relative "daemon/spawner"
require_relative "daemon/children"
require_relative "daemon/ops/start"
require_relative "daemon/ops/resume"
require_relative "daemon/ops/stop"
require_relative "daemon/recovery"
require_relative "daemon/mux_probe"
require_relative "daemon/hooks_loop"
require_relative "daemon/waiting_loop"
