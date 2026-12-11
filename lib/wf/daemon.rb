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

    attr_reader :env, :clock, :paths, :pid, :started_at, :wf_argv, :children, :recovery, :hooks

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

    # out: where the daemon's own lines go. signals: the ones that stop it
    # (none in tests, which call #stop). herdr_up: ->(env) { bool }, whether
    # herdr's server answers (recovery waits for it, polling each herdr_poll
    # seconds, for at most herdr_wait; status keeps its answer herdr_ttl
    # seconds and waits at most herdr_probe_wait seconds for one).
    def initialize(env:, clock: Clock.new, out: $stderr, wf_argv: nil, signals: %w[TERM INT], herdr_up: nil,
                   herdr_poll: 1, herdr_wait: nil, herdr_ttl: HerdrProbe::TTL, herdr_probe_wait: HerdrProbe::WAIT)
      @env = env
      @clock = clock
      @out = out
      @wf_argv = wf_argv || Daemon.default_wf_argv(env)
      @signals = signals
      @paths = Paths.new(env)
      @children = Children.new(self)
      @herdr_up = herdr_up || ->(e) { Adapters::Herdr.new(env: e, invocation_dir: Dir.pwd).server_up? }
      @herdr_probe = HerdrProbe.new(@herdr_up, env, ttl: herdr_ttl, wait: herdr_probe_wait)
      @herdr_poll = herdr_poll
      @herdr_wait = herdr_wait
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
      why.to_s.empty? ? "the daemon is stopping" : "the daemon is stopping (#{why})"
    end

    # herdr as status reports it: "waiting" while recovery waits for it;
    # otherwise as herdr answers now (HerdrProbe, recovery's polls among its
    # answers): "up", "unreachable" or "not installed". Recovery's own state,
    # which decides holding runs, is its own.
    def herdr
      @recovery&.herdr == "waiting" ? "waiting" : @herdr_probe.state
    end

    private

    # Under the lock: announce, bind, boot, serve; on the way out remove the
    # socket and daemon.json (the lock is released by its caller).
    def hold
      @pid = Process.pid
      @started_at = @clock.now.utc.iso8601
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
      ChildWake.remove(@wake_w)
      previous&.each { |sig, handler| Signal.trap(sig, handler || "DEFAULT") }
      socket&.close
      [@paths.socket, @paths.json].each { |f| FileUtils.rm_f(f) }
    end

    # What the daemon does before it serves. Slices add a line each:
    # 08 recovers the runs it held: the registry is swept here, and the wait
    # for herdr and the resumes run in a thread, so status answers meanwhile.
    # Inbox hooks 10 polls each configured hook, a thread per hook.
    def boot
      @recovery = Recovery.new(self, herdr_up: @herdr_probe.observing(@herdr_up), poll: @herdr_poll, wait: @herdr_wait || Recovery::HERDR_WAIT,
                                     out: @out)
      @recovery.start
      @hooks = HooksLoop.new(self, out: @out)
      @hooks.start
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
require_relative "daemon/herdr_probe"
require_relative "daemon/hooks_loop"
